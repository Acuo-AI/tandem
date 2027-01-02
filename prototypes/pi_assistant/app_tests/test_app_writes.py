import asyncio
import json
import os
import sys
import uuid
from collections.abc import AsyncIterator
from pathlib import Path
from types import SimpleNamespace

import pytest
import pytest_asyncio
import uvicorn

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from pi_assistant import app_bridge, app_model
from pi_assistant.process import PiFailure

pytestmark = pytest.mark.asyncio
Pipe = tuple[app_model.AppModelTransport, int, int]


def encode(frame: dict) -> bytes:
    return json.dumps(frame, separators=(',', ':'), allow_nan=False).encode() + b'\n'


def sized(size: int) -> dict:
    frame = {'op': 'complete', 'messages': [{'role': 'user', 'content': ''}]}
    frame['messages'][0]['content'] = 'x' * (size - len(encode(frame)))
    return frame


def fill(writer: int) -> int:
    block = b'.' * os.fpathconf(writer, 'PC_PIPE_BUF')
    count = 0
    while True:
        try:
            count += os.write(writer, block)
        except BlockingIOError:
            return count


def read(reader: int) -> bytes:
    data = bytearray()
    while True:
        try:
            part = os.read(reader, 65536)
        except BlockingIOError:
            break
        if not part:
            break
        data.extend(part)
    return bytes(data)


async def drain(transport: app_model.AppModelTransport, reader: int) -> bytes:
    data = bytearray()
    async with asyncio.timeout(1):
        while transport.outgoing:
            data.extend(read(reader))
            await asyncio.sleep(.001)
    assert not transport.closed.is_set()
    assert transport.write_timer is None
    data.extend(read(reader))
    return bytes(data)


@pytest_asyncio.fixture
async def pipe(monkeypatch: pytest.MonkeyPatch) -> AsyncIterator[Pipe]:
    transport = app_model.AppModelTransport(str(uuid.uuid4()), str(uuid.uuid4()), request_timeout=1)
    transport.scopes[('subject', 'foreground')] = {'mode': 'assistant'}
    reader, writer = os.pipe()
    os.set_blocking(reader, False)
    os.set_blocking(writer, False)
    monkeypatch.setattr(app_model, '_OUTPUT', writer)
    try:
        yield transport, reader, writer
    finally:
        await transport.stop()
        os.close(writer)
        os.close(reader)


def request(transport: app_model.AppModelTransport) -> asyncio.Task:
    event = {'type': 'model', 'id': str(uuid.uuid4()), 'context': {'messages': sized(922)['messages']}}
    return asyncio.create_task(transport.complete(event, 'subject', 'foreground', 'assistant'))


async def test_partial_frame_resumes_after_interruption_and_backpressure(pipe: Pipe, monkeypatch: pytest.MonkeyPatch) -> None:
    transport, reader, writer = pipe
    attempts = []

    def write(fd: int, data: memoryview) -> int:
        attempts.append(bytes(data))
        if len(attempts) == 1:
            return os.write(fd, data[:512])
        if len(attempts) == 2:
            raise InterruptedError
        if len(attempts) == 3:
            raise BlockingIOError
        return os.write(fd, data)

    monkeypatch.setattr(app_model, 'os', SimpleNamespace(write=write))
    first, second = sized(922), {'op': 'scoped'}
    expected = encode(first)
    transport.send(first)
    timer = transport.write_timer
    transport.send(second)
    assert await drain(transport, reader) == expected + encode(second)
    assert attempts == [expected, expected[512:], expected[512:], expected[512:], encode(second)]
    assert timer.cancelled() and not asyncio.get_running_loop().remove_writer(writer)
    transport._flush()
    assert read(reader) == b''


async def test_full_pipe_preserves_order_at_frame_limit(pipe: Pipe) -> None:
    transport, reader, writer = pipe
    count = fill(writer)
    first = {'op': 'ready', 'channel': transport.channel, 'port': 4321}
    second = sized(65536)
    transport.send(first)
    transport.send(second)
    call = request(transport)
    await asyncio.sleep(.01)
    assert len(transport.pending) == 1 and not call.done()
    received = await drain(transport, reader)
    prefix = b'.' * count + encode(first) + encode(second)
    assert received.startswith(prefix)
    frame = app_model.decode_frame(received[len(prefix):])
    assert frame['op'] == 'complete' and frame['messages'] == sized(922)['messages']
    transport.receive({'op': 'reply', 'id': frame['id'], 'ok': True, 'result': {'answer': 'ok'}})
    assert await call == {'answer': 'ok'} and not transport.pending
    assert not asyncio.get_running_loop().remove_writer(writer)


async def test_invalid_frames_never_enter_pipe_or_pending_set(pipe: Pipe) -> None:
    transport, reader, _ = pipe
    with pytest.raises(PiFailure, match='app_frame'):
        transport.send(sized(65537))
    with pytest.raises(ValueError):
        transport.send({'rate': float('nan')})
    with pytest.raises(PiFailure, match='app_frame'):
        await transport.tool_request('tool_call', 'subject', 'foreground', 'assistant', {'arguments': {'text': 'x' * 65536}})
    assert not transport.outgoing and not transport.pending
    assert not transport.closed.is_set() and read(reader) == b''


async def test_unsent_request_cannot_be_confirmed(pipe: Pipe) -> None:
    transport, _, writer = pipe
    fill(writer)
    call = request(transport)
    await asyncio.sleep(0)
    with pytest.raises(PiFailure, match='app_reply'):
        transport.receive({'op': 'reply', 'id': next(iter(transport.pending)), 'ok': True, 'result': {}})
    await transport.stop()
    with pytest.raises(PiFailure, match='app_unconfirmed'):
        await call


async def test_writer_registration_failure_removes_callback_and_timer(pipe: Pipe, monkeypatch: pytest.MonkeyPatch) -> None:
    transport, _, writer = pipe
    fill(writer)
    loop = asyncio.get_running_loop()
    register = loop.add_writer
    timers = []

    def fail(fd, callback):
        register(fd, callback)
        timers.append(transport.write_timer)
        raise OSError

    monkeypatch.setattr(loop, 'add_writer', fail)
    with pytest.raises(PiFailure, match='app_closed'):
        await request(transport)
    assert timers[0].cancelled() and not loop.remove_writer(writer)
    assert transport.closed.is_set() and not transport.pending and not transport.outgoing


async def test_reader_closure_during_write_settles_request(monkeypatch: pytest.MonkeyPatch) -> None:
    reader, writer = os.pipe()
    os.set_blocking(writer, False)
    monkeypatch.setattr(app_model, '_OUTPUT', writer)
    transport = app_model.AppModelTransport(str(uuid.uuid4()), str(uuid.uuid4()))
    transport.scopes[('subject', 'foreground')] = {'mode': 'assistant'}
    try:
        fill(writer)
        call = request(transport)
        await asyncio.sleep(0)
        os.close(reader)
        with pytest.raises(PiFailure, match='app_unconfirmed'):
            await asyncio.wait_for(call, 1)
        assert transport.closed.is_set() and not transport.pending and not transport.outgoing
        assert transport.write_timer is None and not asyncio.get_running_loop().remove_writer(writer)
    finally:
        await transport.stop()
        os.close(writer)


async def test_ready_write_failure_requests_server_shutdown(pipe: Pipe, monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    _, _, writer = pipe
    server = SimpleNamespace(started=True, should_exit=False)

    writes = []

    async def serve(sockets: list) -> None:
        await asyncio.sleep(0)
        assert server.should_exit and writes == [(writer, 'ready')]

    def fail(fd: int, data: memoryview) -> int:
        writes.append((fd, app_model.decode_frame(bytes(data))['op']))
        raise BrokenPipeError

    server.serve = serve
    monkeypatch.setattr(uvicorn, 'Server', lambda config: server)
    monkeypatch.setattr(app_bridge, 'create_app', lambda *args, **kwargs: None)
    monkeypatch.setattr(app_model, 'os', SimpleNamespace(write=fail))
    await app_bridge.serve({'channel': str(uuid.uuid4()), 'profile': str(uuid.uuid4()), 'request_timeout': 1,
                            'transport': 'app-owned-mock', 'port': 0, 'root': tmp_path, 'node': '', 'ui_capability': ''})


@pytest.mark.parametrize('failure', ['deadline', 'stop', 'broken', 'zero'])
async def test_write_failure_settles_all_requests_and_disarms_writer(pipe: Pipe, monkeypatch: pytest.MonkeyPatch, failure: str) -> None:
    transport, reader, writer = pipe
    count = fill(writer)
    loop = asyncio.get_running_loop()
    start = loop.time()
    first = request(transport)
    second = asyncio.create_task(transport.tools('subject', 'foreground', 'assistant'))
    await asyncio.sleep(.01)
    timer = transport.write_timer
    assert timer is not None and len(transport.pending) == 2
    if failure == 'stop':
        await transport.stop()
    elif failure in ('broken', 'zero'):
        def fail(fd: int, data: memoryview) -> int:
            if failure == 'zero':
                return 0
            raise BrokenPipeError
        monkeypatch.setattr(app_model, 'os', SimpleNamespace(write=fail))
        assert read(reader) == b'.' * count
    await asyncio.wait_for(transport.closed.wait(), 1)
    if failure == 'deadline':
        assert .45 <= loop.time() - start < 1
    for task in (first, second):
        with pytest.raises(PiFailure, match='app_unconfirmed'):
            await task
    assert timer.cancelled() and not loop.remove_writer(writer)
    assert not transport.pending and not transport.outgoing and not transport.scopes
    with pytest.raises(PiFailure, match='app_closed'):
        transport.send(sized(922))
    transport._flush()
    assert read(reader) in (b'', b'.' * count)


@pytest.mark.parametrize('index', [0, 1])
async def test_cancel_before_first_byte_keeps_other_request(pipe: Pipe, index: int) -> None:
    transport, reader, writer = pipe
    count = fill(writer)
    requests = [request(transport), request(transport)]
    await asyncio.sleep(0)
    identifiers = list(transport.pending)
    requests[index].cancel()
    assert read(reader) == b'.' * count
    transport._flush()
    with pytest.raises(asyncio.CancelledError):
        await requests[index]
    frame = app_model.decode_frame(await drain(transport, reader))
    assert frame['id'] == identifiers[1 - index]
    transport.receive({'op': 'reply', 'id': frame['id'], 'ok': True, 'result': {}})
    assert await requests[1 - index] == {}
    assert not transport.pending


async def test_cancel_mid_frame_cannot_dispatch_or_append_other_request(pipe: Pipe, monkeypatch: pytest.MonkeyPatch) -> None:
    transport, reader, writer = pipe
    blocked = False

    def write(fd: int, data: memoryview) -> int:
        nonlocal blocked
        if blocked:
            raise BlockingIOError
        blocked = True
        return os.write(fd, data[:512])

    monkeypatch.setattr(app_model, 'os', SimpleNamespace(write=write))
    first, second = request(transport), request(transport)
    await asyncio.sleep(0)
    timer = transport.write_timer
    first.cancel()
    blocked = False
    transport._flush()
    with pytest.raises(asyncio.CancelledError):
        await first
    with pytest.raises(PiFailure, match='app_unconfirmed'):
        await second
    assert transport.closed.is_set() and not transport.pending and not transport.outgoing
    assert timer.cancelled() and not asyncio.get_running_loop().remove_writer(writer)
    transport._flush()
    prefix = read(reader)
    assert len(prefix) == 512 and b'\n' not in prefix


@pytest.mark.parametrize('timeout', [False, True])
@pytest.mark.parametrize('partial', [False, True])
async def test_sent_request_keeps_cancel_and_accepts_late_reply(
    pipe: Pipe, monkeypatch: pytest.MonkeyPatch, timeout: bool, partial: bool,
) -> None:
    transport, reader, writer = pipe
    attempts = []
    if partial:
        def write(fd: int, data: memoryview) -> int:
            attempts.append(bytes(data))
            if len(attempts) == 1:
                return os.write(fd, data[:512])
            if len(attempts) == 2:
                raise BlockingIOError
            return os.write(fd, data)

        monkeypatch.setattr(app_model, 'os', SimpleNamespace(write=write))

    call = request(transport)
    await asyncio.sleep(0)
    received = await drain(transport, reader)
    frame = app_model.decode_frame(received)
    assert received == encode(frame) and not call.done()
    request_id, = transport.pending
    assert frame == {'op': 'complete', 'id': request_id, 'channel': transport.channel,
                     'mode': 'assistant', 'messages': sized(922)['messages']}
    if partial:
        assert attempts[:3] == [received, received[512:], received[512:]]
    count = fill(writer)
    if not timeout:
        call.cancel()
    with pytest.raises(asyncio.TimeoutError if timeout else asyncio.CancelledError):
        await call
    cancel = {'op': 'cancel', 'id': frame['id'], 'channel': transport.channel}
    transport.receive({'op': 'reply', 'id': frame['id'], 'ok': False, 'error': 'canceled'})
    assert await drain(transport, reader) == b'.' * count + encode(cancel)
    assert not transport.pending and not transport.closed.is_set()
