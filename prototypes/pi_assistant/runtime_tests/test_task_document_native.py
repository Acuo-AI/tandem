import asyncio
import json
import os
from pathlib import Path
import subprocess
import sys

import httpx
from pi_assistant.bridge import create_app
from pi_assistant.task_store import TaskStore


def test_document_result_and_native_consumer(tmp_path):
    calls = []
    markdown = 'Keep literal [1] and [2].\n\n## Sources\n\nThese are document notes.\n\n```text\n[3] is literal\n```\n\n[Unsafe](file:///private/fixture)\n\n![Remote image](https://image.invalid/pixel.png)'


    class Model:
        kind = 'app-owned-mock'

        async def start(self):
            pass

        async def stop(self):
            pass

        async def wait_scope(self, *args):
            pass

        async def complete(self, event, subject, role, mode):
            assert role == 'document' and mode == 'assistant'
            messages = event['context']['messages']
            calls.append(subject)
            content = {'sections': [{'heading': 'Plan', 'instructions': 'Preserve the supplied notes.'}]} if 'Plan at most' in messages[0]['content'] else {'text': markdown}
            return {'content': [{'type': 'text', 'text': json.dumps(content)}]}

    async def exercise():
        token = 'a' * 72
        app = create_app(tmp_path / 'runtime', 'node', model_transport=Model(), ui_capability=token)
        store = app.state.runtime.store
        worker = app.state.runtime.dispatcher.workers['document']
        assert worker.tools == ('model',)
        assert worker.timeout_seconds > 30
        async with app.router.lifespan_context(app):
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url='http://127.0.0.1', headers={'Authorization': 'Bearer ' + token}) as client:
                request = {'worker_type': 'document', 'idempotency_key': 'document-acceptance', 'payload': {
                    'title': 'Working plan', 'brief': 'Write from these supplied notes.', 'inputs': [markdown],
                    'max_sections': 1, 'assistant_id': 'assistant', 'conversation_id': 'chat',
                    'originating_message_id': 'message', 'transport': 'app-owned-mock'}}
                bad = await client.post('/tasks', json={**request, 'idempotency_key': 'invalid', 'payload': {**request['payload'], 'native_binding': {'id': 'forbidden'}}})
                assert bad.status_code == 422
                assert calls == []
                created = await client.post('/tasks', json=request)
                assert created.status_code == 201
                task_id = created.json()['id']
                replay = await client.post('/tasks', json=request)
                assert replay.status_code == 201 and replay.json()['id'] == task_id
                for _ in range(500):
                    response = await client.get('/tasks/' + task_id)
                    snapshot = response.json()
                    if snapshot['state'] in {'completed', 'failed', 'needs_decision'}:
                        break
                    await asyncio.sleep(0.005)
                assert snapshot['state'] == 'completed', snapshot['state']
                assert calls == [task_id] * 3
                assert snapshot['result']['markdown'] == '# Working plan\n\n## Plan\n\n' + markdown + '\n'
                artifact = snapshot['result']['display_blocks'][0]
                assert artifact == {'type': 'artifact', 'artifact': {'id': task_id, 'title': 'Working plan', 'report': snapshot['result']['markdown'], 'sources': []}}
                assert snapshot['result']['spoken_text'] == 'The document is ready.'
                assert markdown not in snapshot['result']['spoken_text']
                assert len((await client.get('/tasks')).json()['tasks']) == 1
                assert sum(event['kind'] == 'completed' for event in store.events(task_id=task_id)) == 1
                assert TaskStore(store.path).get(task_id)['result'] == snapshot['result']
                return snapshot

    snapshot = asyncio.run(exercise())
    output = tmp_path / 'completed-document.json'
    output.write_text(json.dumps(snapshot))
    native = os.environ.get('TANDEM_NATIVE_DOCUMENT_TEST') == '1'
    consumer = None
    if native:
        assert sys.platform == 'darwin'
        repo = Path(__file__).resolve().parents[3]
        binary = repo / 'apps/tandem-mac/.build/debug/Tandem'
        result = subprocess.run([str(binary), '--document-artifact-selftest', '--snapshot', str(output)], capture_output=True, text=True, timeout=20)
        assert result.returncode == 0, result.stdout + result.stderr
        consumer = json.loads(result.stdout)
        assert consumer['api_snapshot'] is True
        assert consumer['artifact_id'] == snapshot['id'] and consumer['artifact_count'] == 1
        assert consumer['content_preserved'] and consumer['typed_roundtrip'] and consumer['speech_uses_spoken_text_only']
        assert consumer['automatic_task_discovery'] is False and consumer['visible_launch'] is False
    evidence = os.environ.get('TANDEM_DOCUMENT_TEST_EVIDENCE')
    if evidence:
        destination = Path(evidence)
        destination.mkdir(parents=True, exist_ok=True)
        (destination / 'completed-document.json').write_text(json.dumps(snapshot, indent=2) + '\n')
        (destination / 'consumer-result.json').write_text(json.dumps({'native_consumer': consumer, 'task_id': snapshot['id'], 'model_calls': len(calls), 'provider_calls': 0, 'task_count': 1, 'artifact_id': snapshot['result']['display_blocks'][0]['artifact']['id']}, indent=2) + '\n')
