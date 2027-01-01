import asyncio
import json
import os
import re
import uuid
from collections import deque
from dataclasses import dataclass
from typing import Any, Protocol

from .native import NativeMockTransport, identifier
from .process import PiFailure


_OUTPUT = 1
_WRITE_TIMEOUT = .5


@dataclass
class _Frame:
    data: memoryview
    request_id: str | None
    deadline: float
    offset: int = 0
    waiter: asyncio.Future[dict[str, Any]] | None = None


class ModelTransport(Protocol):
    async def start(self) -> None: ...
    async def stop(self) -> None: ...
    async def complete(self, event: dict[str, Any], task_id: str, role: str, mode: str) -> dict[str, Any]: ...
    async def document_handoff(self, subject: str, task_id: str) -> None: ...
    async def tools(self, subject: str, role: str, mode: str) -> list[dict[str, Any]]: ...
    async def tool_call(self, event: dict[str, Any], subject: str, role: str, mode: str) -> Any: ...


def decode_frame(data: bytes) -> dict[str, Any]:
    def pairs(items):
        result = {}
        for key, value in items:
            if key in result:
                raise ValueError('duplicate')
            result[key] = value
        return result
    if len(data) > 65536 or not data.endswith(b'\n'):
        raise PiFailure('app_frame')
    value = json.loads(data, object_pairs_hook=pairs, parse_constant=lambda _: (_ for _ in ()).throw(ValueError('number')))
    if not isinstance(value, dict):
        raise PiFailure('app_frame')
    return value


class AppModelTransport:
    def __init__(self, channel: str, profile: str, request_timeout: float = 5, kind: str = 'app-owned-mock', persistent: bool = False):
        if kind not in ('app-owned-mock', 'app-owned-provider-fixture', 'app-owned-openrouter'):
            raise PiFailure('app_transport')
        self.request_limit = 1000 if persistent else 12
        self.kind = kind
        if not isinstance(request_timeout, (float, int)) or not 1 <= request_timeout <= 35:
            raise PiFailure("app_deadline")
        self.request_timeout = request_timeout
        self.channel = identifier(channel)
        self.profile = identifier(profile)
        self.scopes: dict[tuple[str, str], dict[str, str]] = {}
        self.pending: dict[str, asyncio.Future[dict[str, Any]]] = {}
        self.seen: set[str] = set()
        self.closed = asyncio.Event()
        self.scope_changed = asyncio.Event()
        self.buffer = bytearray()
        self.outgoing: deque[_Frame] = deque()
        self.write_timer: asyncio.TimerHandle | None = None
        self.started = False

    async def start(self) -> None:
        if self.started:
            raise PiFailure('app_started')
        self.started = True
        os.set_blocking(0, False)
        os.set_blocking(_OUTPUT, False)
        asyncio.get_running_loop().add_reader(0, self.readable)

    def readable(self) -> None:
        try:
            data = os.read(0, 4096)
            if not data:
                raise PiFailure('app_closed')
            self.buffer.extend(data)
            while b'\n' in self.buffer:
                line, _, rest = self.buffer.partition(b'\n')
                self.buffer = bytearray(rest)
                self.receive(decode_frame(bytes(line) + b'\n'))
            if len(self.buffer) > 65536:
                raise PiFailure('app_frame')
        except (OSError, ValueError, TypeError, RecursionError, PiFailure):
            self.close()

    def receive(self, frame: dict[str, Any]) -> None:
        if frame.get('op') == 'scope':
            if set(frame) != {'op', 'channel', 'binding'} or frame['channel'] != self.channel:
                raise PiFailure('app_channel')
            value = frame['binding']
            if not isinstance(value, dict) or set(value) != {'scope', 'subject', 'role', 'mode', 'profile', 'assistant', 'conversation'}:
                raise PiFailure('app_scope')
            identifier(value['scope'])
            identifier(value['subject'])
            identifier(value['assistant'])
            identifier(value['conversation'])
            if value['profile'] != self.profile or value['role'] not in {'foreground', 'worker', 'document'} or value['mode'] not in {'assistant', 'focused'} or (value['role'] != 'foreground' and value['mode'] != 'assistant'):
                raise PiFailure('app_scope')
            key = (value['subject'], value['role'])
            if key in self.scopes or len(self.scopes) >= self.request_limit + 4:
                raise PiFailure('app_scope')
            self.scopes[key] = value
            self.scope_changed.set()
            self.send({'op': 'scoped', 'channel': self.channel, 'scope': value['scope']})
        elif frame.get('op') == 'reply':
            ok = frame.get('ok')
            if type(ok) is not bool or set(frame) != {'op', 'id', 'ok', 'result' if ok else 'error'}:
                raise PiFailure('app_reply')
            request_id = identifier(frame['id'])
            if any(item.request_id == request_id for item in self.outgoing):
                raise PiFailure('app_reply')
            future = self.pending.pop(request_id, None)
            if future is None or future.done():
                raise PiFailure('app_reply')
            if ok and isinstance(frame['result'], dict):
                future.set_result(frame['result'])
            else:
                future.set_exception(PiFailure('app_refused'))
        else:
            raise PiFailure('app_operation')

    def send(self, value: dict[str, Any]) -> None:
        if self.closed.is_set():
            raise PiFailure('app_closed')
        data = json.dumps(value, separators=(',', ':'), allow_nan=False).encode() + b'\n'
        if len(data) > 65536:
            raise PiFailure('app_frame')
        deadline = asyncio.get_running_loop().time() + _WRITE_TIMEOUT
        request_id = None if value.get('op') == 'cancel' else value.get('id')
        self.outgoing.append(_Frame(memoryview(data), request_id, deadline))
        if len(self.outgoing) == 1:
            self._flush()
            if self.closed.is_set():
                raise PiFailure('app_closed')

    def _stop_writing(self) -> None:
        if self.write_timer is not None:
            self.write_timer.cancel()
            self.write_timer = None
            asyncio.get_running_loop().remove_writer(_OUTPUT)

    def _flush(self) -> None:
        loop = asyncio.get_running_loop()
        try:
            while self.outgoing:
                frame = self.outgoing[0]
                if loop.time() >= frame.deadline:
                    raise TimeoutError
                if frame.waiter is not None and frame.waiter.cancelled():
                    return
                try:
                    count = os.write(_OUTPUT, frame.data[frame.offset:])
                except (BlockingIOError, InterruptedError):
                    if self.write_timer is None:
                        self.write_timer = loop.call_at(frame.deadline, self.close)
                        loop.add_writer(_OUTPUT, self._flush)
                    return
                if not 0 < count <= len(frame.data) - frame.offset:
                    raise BrokenPipeError
                frame.offset += count
                if frame.offset == len(frame.data):
                    self.outgoing.popleft()
                    self._stop_writing()
        except (OSError, ValueError, RuntimeError):
            self.close()

    def _cancel(self, request_id: str) -> None:
        for index, frame in enumerate(self.outgoing):
            if frame.request_id == request_id:
                self.pending.pop(request_id).cancel()
                if frame.offset:
                    self.close()
                else:
                    del self.outgoing[index]
                    if index == 0:
                        self._stop_writing()
                        self._flush()
                return
        try:
            self.send({'op': 'cancel', 'id': request_id, 'channel': self.channel})
        except PiFailure:
            self.close()

    async def _request(self, frame: dict[str, Any], timeout: float) -> dict[str, Any]:
        request_id = frame['id']
        future = asyncio.get_running_loop().create_future()
        self.pending[request_id] = future
        try:
            self.send(frame)
        except BaseException:
            self.pending.pop(request_id, None)
            if future.done():
                future.exception()
            raise
        waiter = asyncio.shield(future)
        if self.outgoing and self.outgoing[-1].request_id == request_id:
            self.outgoing[-1].waiter = waiter
        try:
            return await asyncio.wait_for(waiter, timeout)
        except (asyncio.CancelledError, asyncio.TimeoutError):
            future.add_done_callback(lambda done: done.exception() if not done.cancelled() else None)
            if not future.done():
                self._cancel(request_id)
            raise

    def validate_scope(self, subject: str, role: str, mode: str, assistant: str, conversation: str) -> None:
        scope = self.scopes.get((subject, role))
        if self.closed.is_set() or scope is None or (scope['mode'], scope['assistant'], scope['conversation']) != (mode, assistant, conversation):
            raise PiFailure('app_unauthorized')

    async def wait_scope(self, subject: str, role: str, mode: str, assistant: str, conversation: str) -> None:
        async def wait() -> None:
            while (subject, role) not in self.scopes and not self.closed.is_set():
                self.scope_changed.clear()
                await self.scope_changed.wait()
            self.validate_scope(subject, role, mode, assistant, conversation)
        try:
            await asyncio.wait_for(wait(), 3)
        except asyncio.TimeoutError:
            raise PiFailure('app_scope_required') from None

    async def complete(self, event: dict[str, Any], task_id: str, role: str, mode: str) -> dict[str, Any]:
        scope = self.scopes.get((task_id, role))
        if event.get('type') != 'model' or scope is None or scope['mode'] != mode or self.closed.is_set():
            raise PiFailure('app_unauthorized')
        request_id = identifier(event.get('id'))
        if request_id in self.seen or len(self.seen) >= self.request_limit:
            raise PiFailure('app_limit')
        messages = NativeMockTransport._messages(event.get('context'))
        for message in messages:
            if message.get('role') == 'user' and isinstance(message.get('content'), list):
                blocks = message['content']
                if any(not isinstance(block, dict) or set(block) != {'type', 'text'} or block['type'] != 'text' or not isinstance(block['text'], str) for block in blocks):
                    raise PiFailure('app_text_only')
                message['content'] = ''.join(block['text'] for block in blocks)
        self.seen.add(request_id)
        return await self._request({'op': 'complete', 'id': request_id, 'channel': self.channel, **scope, 'messages': messages}, self.request_timeout)

    async def tools(self, subject: str, role: str, mode: str) -> list[dict[str, Any]]:
        result = await self.tool_request('tool_catalog', subject, role, mode)
        catalog = result.get('tools')
        if not isinstance(catalog, list):
            raise PiFailure('app_catalog')
        names = set()
        for tool in catalog:
            if not isinstance(tool, dict) or set(tool) != {'name', 'description', 'parameters'} or not isinstance(tool['name'], str) or not re.fullmatch(r'mcp_[a-f0-9]{40}', tool['name']) or tool['name'] in names or not isinstance(tool['description'], str) or not isinstance(tool['parameters'], dict):
                raise PiFailure('app_catalog')
            names.add(tool['name'])
        return catalog

    async def tool_call(self, event: dict[str, Any], subject: str, role: str, mode: str) -> Any:
        call_id, name, arguments = event.get('call_id'), event.get('name'), event.get('args')
        if not isinstance(call_id, str) or not 1 <= len(call_id.encode()) <= 128 or any(ord(c) < 32 or ord(c) == 127 for c in call_id) or not isinstance(name, str) or not re.fullmatch(r'mcp_[a-f0-9]{40}', name) or not isinstance(arguments, dict):
            raise PiFailure('app_tool')
        result = await self.tool_request('tool_call', subject, role, mode, {'call_id': call_id, 'name': name, 'arguments': arguments})
        if set(result) != {'value'} or len(json.dumps(result['value'], separators=(',', ':'), ensure_ascii=False).encode()) > 8192:
            raise PiFailure('app_tool')
        return result['value']

    async def document_handoff(self, subject: str, task_id: str) -> None:
        result = await self.tool_request('document_handoff', subject, 'foreground', 'assistant', {'task_id': identifier(task_id)})
        if result != {'task_id': task_id}:
            raise PiFailure('app_document_handoff')

    async def tool_request(self, op: str, subject: str, role: str, mode: str, payload: dict[str, Any] | None = None) -> dict[str, Any]:
        scope = self.scopes.get((subject, role))
        if scope is None or scope['mode'] != mode or self.closed.is_set():
            raise PiFailure('app_unauthorized')
        request_id = str(uuid.uuid4())
        return await self._request({'op': op, 'id': request_id, 'channel': self.channel, **scope, **(payload or {})}, 23)

    def close(self) -> None:
        self._stop_writing()
        self.outgoing.clear()
        if self.started:
            asyncio.get_running_loop().remove_reader(0)
        self.closed.set()
        self.scope_changed.set()
        for future in self.pending.values():
            if not future.done():
                future.set_exception(PiFailure('app_unconfirmed'))
        self.pending.clear()
        self.scopes.clear()

    async def stop(self) -> None:
        self.close()
