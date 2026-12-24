"""在离线后端镜像中验证安装时的网卡选择、配置生成和浏览器登录来源。"""

import sys
import unittest
from io import StringIO
from pathlib import Path
from types import SimpleNamespace

from ruamel.yaml import YAML

from bisheng.core.config.settings import PlatformAuthSettings
from bisheng.user.domain.services.platform_origin import browser_origin_allowed

DOCKER = Path(__file__).resolve().parents[3] / "docker"
sys.path.insert(0, str(DOCKER / "lib"))
from platform_origin import configure


ROUTES = "default via 192.168.31.1 dev ens33 proto static metric 100"
LAN = "2: ens33    inet 192.168.31.102/24 brd 192.168.31.255 scope global ens33"
OTHER = "3: eth1    inet 10.0.0.8/24 scope global eth1"
BRIDGES = """4: docker0    inet 172.17.0.1/16 scope global docker0
5: br-bsrunner    inet 172.30.166.1/24 scope global br-bsrunner"""


class OfflineOriginTest(unittest.TestCase):
    def test_template_and_browser(self):
        yaml = YAML()
        config = yaml.load(DOCKER / "bisheng/config/config.yaml")
        origin = configure(config, "3001", "", ROUTES, "\n".join([BRIDGES, OTHER, LAN]))
        self.assertEqual(origin, "http://192.168.31.102:3001")
        output = StringIO()
        yaml.dump(config, output)
        self.assertIn("!env", output.getvalue())
        auth = PlatformAuthSettings(**yaml.load(output.getvalue())["platform_auth"])
        self.assertEqual(auth.public_origin, origin)
        self.assertEqual(auth.allowed_browser_origins.count(origin), 1)
        state = SimpleNamespace(platform_auth_settings=auth)
        req = SimpleNamespace(app=SimpleNamespace(state=state), headers={"origin": origin})
        self.assertTrue(browser_origin_allowed(req))
        req.headers["origin"] = "http://10.0.0.8:3001"
        self.assertFalse(browser_origin_allowed(req))

    def test_isolated_lan_and_custom_port(self):
        config = {"platform_auth": {"allowed_browser_origins": ["http://localhost:3001", "http://127.0.0.1:3001"]}}
        origin = configure(config, "9081", "", "", BRIDGES + "\n" + LAN)
        self.assertEqual(origin, "http://192.168.31.102:9081")
        self.assertEqual(config["platform_auth"]["allowed_browser_origins"],
                         ["http://localhost:9081", "http://127.0.0.1:9081", origin])
        self.assertEqual(configure({}, "80", "", ROUTES, LAN), "http://192.168.31.102")

    def test_explicit_and_configured_origins(self):
        config = {"platform_auth": {"allowed_browser_origins": ["https://other.example.com"]}}
        origin = configure(config, "3001", "https://AI.example.com:443/", "", "")
        self.assertEqual(origin, "https://ai.example.com")
        self.assertEqual(configure(config, "3001", "", ROUTES, LAN), origin)
        self.assertEqual(config["platform_auth"]["allowed_browser_origins"], ["https://other.example.com", origin])

    def test_no_guessing(self):
        for addresses in ("", BRIDGES, OTHER + "\n" + LAN):
            with self.assertRaisesRegex(SystemExit, "BISHENG_PUBLIC_ORIGIN"):
                configure({}, "3001", "", "", addresses)

    def test_invalid_input(self):
        for port, origin in [("0", ""), ("65536", ""), ("3001", "https://ai.example.com/onboarding"),
                             ("3001", "https://*.example.com"), ("3001", "http://example.com:99999")]:
            with self.assertRaises(SystemExit):
                configure({}, port, origin, ROUTES, LAN)


if __name__ == "__main__":
    unittest.main()
