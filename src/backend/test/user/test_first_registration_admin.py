"""默认管理员在启动时创建，普通注册用户始终使用普通用户角色。"""

from contextlib import asynccontextmanager
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock

import pytest

from bisheng.common import init_data
from bisheng.common.services.config_service import ConfigService
from bisheng.core.config.settings import Settings
from bisheng.database.constants import AdminRole, DefaultRole
from bisheng.user.domain.models.user import User, UserCreate
from bisheng.user.domain.services import user as users
from bisheng.user.domain.services.account_identity_service import AccountIdentityService
from bisheng.user.domain.services.user import UserService


def test_retired_admin_and_unknown_yaml_keys_warn_without_blocking_startup(tmp_path, monkeypatch):
    from bisheng.common.services import config_service

    log = MagicMock()
    monkeypatch.setattr(config_service, "logger", log)
    source = tmp_path / "legacy.yaml"
    source.write_text("admin:\n  user_name: legacy\n  password: must-not-log-this\n")
    loaded = ConfigService.load_settings_from_yaml(str(source))
    assert "admin" not in Settings.model_fields
    assert not hasattr(loaded, "admin")
    assert "must-not-log-this" not in str(log.mock_calls)
    log.warning.assert_called_once()
    log.reset_mock()
    source.write_text("unknown_deployment_setting: true\n")
    loaded = ConfigService.load_settings_from_yaml(str(source))
    assert "unknown_deployment_setting" not in loaded.model_dump()
    log.warning.assert_called_once()
    assert "unknown_deployment_setting" in str(log.warning.call_args)


async def test_startup_creates_default_admin(monkeypatch):
    session = MagicMock()
    session.exec = AsyncMock(return_value=SimpleNamespace(first=lambda: None))

    @asynccontextmanager
    async def session_factory():
        yield session

    monkeypatch.setattr(init_data, "get_async_db_session", session_factory)
    created = User(
        user_id=1,
        user_name=init_data.DEFAULT_ADMIN_USERNAME,
        external_id=init_data.DEFAULT_ADMIN_USERNAME,
        password="digest",
    )
    create = AsyncMock(return_value=created)
    sync = AsyncMock()
    tenant = AsyncMock()
    guest = AsyncMock()
    monkeypatch.setattr(AccountIdentityService, "acreate_local", create)
    monkeypatch.setattr(users.LegacyRBACSyncService, "sync_user_auth_created", sync)
    monkeypatch.setattr(UserService, "_ensure_user_default_tenant_association", tenant)
    monkeypatch.setattr(UserService, "_ensure_user_guest_department_membership", guest)

    result = await init_data._init_default_admin()

    assert result is created
    pending_user = create.await_args.args[0]
    assert pending_user.user_name == "sysadmin"
    assert pending_user.external_id == "sysadmin"
    assert pending_user.system_purpose == "default_admin"
    assert pending_user.password == "6d07df55e85415e6e856fd04d1ca2caa"
    create.assert_awaited_once_with(pending_user, role_ids=[AdminRole], group_ids=[])
    sync.assert_awaited_once_with(1, [AdminRole])
    tenant.assert_awaited_once_with(1, tenant_id=1)
    guest.assert_awaited_once_with(1)


@pytest.mark.parametrize("user_id", [1, 2])
async def test_registration_always_uses_default_role(monkeypatch, user_id):
    monkeypatch.setattr(
        users,
        "settings",
        SimpleNamespace(get_from_db=lambda _: False, multi_tenant=SimpleNamespace(enabled=False)),
    )

    async def persist(row, **kwargs):
        assert kwargs == {"role_ids": [DefaultRole]}
        row.user_id = user_id
        return row

    create = AsyncMock(side_effect=persist)
    monkeypatch.setattr(AccountIdentityService, "acreate_local", create)
    sync = AsyncMock()
    monkeypatch.setattr(users.LegacyRBACSyncService, "sync_user_auth_created", sync)
    monkeypatch.setattr(users.UserService, "decrypt_md5_password_strict", lambda _: "encrypted-password-hash")
    monkeypatch.setattr(users.UserService, "_resolve_registration_tenant_id", AsyncMock(return_value=1))
    for helper in (
        "_ensure_user_default_tenant_association",
        "_ensure_user_guest_department_membership",
        "areconcile_first_user_dashboard_permissions",
    ):
        monkeypatch.setattr(users.UserService, helper, AsyncMock())

    row = await users.UserService.user_register(
        UserCreate(user_name="registered", external_id="person-id", password="ciphertext")
    )

    assert row.external_id == "person-id"
    sync.assert_awaited_once_with(row.user_id, [DefaultRole])
    create.assert_awaited_once()
