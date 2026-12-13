import main


def route_paths() -> set[str]:
    return set(main.app.openapi()['paths'])


def test_callerless_capabilities_are_not_registered() -> None:
    for name in ('knowledge', 'user_profile', 'reminders'):
        assert name not in main.CAPABILITIES


def test_knowledge_restore_and_reject_stay_mounted() -> None:
    paths = route_paths()
    assert '/knowledge/restore' in paths
    assert '/knowledge/reject' in paths


def test_callerless_routes_are_not_mounted() -> None:
    paths = route_paths()
    assert '/knowledge/query' not in paths
    assert not any(p.startswith('/profile/') or p.startswith('/reminders') for p in paths)


def test_uncalled_capabilities_are_not_registered() -> None:
    for name in ('search', 'images', 'knowledge_groom'):
        assert name not in main.CAPABILITIES


def test_uncalled_routes_are_not_mounted() -> None:
    paths = route_paths()
    for path in ('/search', '/images/search', '/knowledge/groom_pass'):
        assert path not in paths


def test_in_process_functions_remain_importable() -> None:
    import inspect

    from routers.pulse import _vera
    from routers.websearch import SearchRequest, search

    assert inspect.iscoroutinefunction(search)
    assert SearchRequest
    assert _vera


def test_modules_expose_no_router() -> None:
    from routers import images, knowledge_groom, websearch

    for module in (images, websearch, knowledge_groom):
        assert not hasattr(module, 'router')


def test_block_only_modules_are_not_mounted() -> None:
    from routers import updates, weather

    for name in ('weather', 'updates'):
        assert name not in main.CAPABILITIES
    for module in (weather, updates):
        assert not hasattr(module, 'router')



_LEGACY_WATCH = {
    'SCHEDULE_HOME_RECONCILE': '0 3 * * *',
    'SCHEDULE_HOME_RECONCILE_ENABLED': 'true',
    'HOME_LIVE_SOURCE_INDEX': '[]',
    'HOME_LIVE_SOURCE_INDEX_PATH': '/nonexistent/live_sources.json',
    'HOME_RECONCILE_DB_PATH': '/nonexistent/home_reconcile.db',
}

_STARTUP_CHECK = (
    "import main\n"
    "from routers import builtin_capabilities, scheduler\n"
    "builtin_capabilities.load()\n"
    "paths = set(main.app.openapi()['paths'])\n"
    "assert 'home_reconcile' not in main.CAPABILITIES\n"
    "assert 'home_reconcile' not in scheduler.builtin_jobs()\n"
    "assert 'home_reconcile' not in scheduler.GATES\n"
    "assert not any(p.startswith('/home/reconcile') for p in paths), sorted(paths)\n"
    "assert 'home_model' in scheduler.builtin_jobs()\n"
)


def _start(extra: dict[str, str]) -> None:
    import os
    import pathlib
    import subprocess
    import sys

    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_') and k not in _LEGACY_WATCH}
    env.update(extra)
    root = pathlib.Path(__file__).resolve().parents[1]
    result = subprocess.run([sys.executable, '-c', _STARTUP_CHECK], cwd=root, env=env, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr


def test_device_watch_is_not_shipped_with_old_settings() -> None:
    _start(_LEGACY_WATCH)


def test_device_watch_is_not_shipped_without_old_settings() -> None:
    _start({})


def test_home_assistant_no_longer_promises_the_watch() -> None:
    from routers.integrations_registry import REGISTRY

    unlocks = ' '.join(REGISTRY['home_assistant']['unlocks']).lower()
    assert 'reconcil' not in unlocks
