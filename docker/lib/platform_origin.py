"""在离线后端镜像中为首次安装生成登录来源，宿主机仅提供本机路由和地址。"""

import sys
from ipaddress import IPv4Address
from urllib.parse import urlsplit

from ruamel.yaml import YAML

from bisheng.core.config.settings import PlatformAuthSettings


def host_ipv4(routes, addresses):
    # 只使用默认路由对应的网卡。无默认路由的隔离网络必须有唯一可用地址。
    devices = set()
    for line in routes.splitlines():
        fields = line.split()
        devices.update(fields[i + 1] for i, name in enumerate(fields[:-1]) if name == "dev")

    candidates = set()
    for line in addresses.splitlines():
        fields = line.split()
        if len(fields) < 4 or fields[2] != "inet":
            continue
        device = fields[1].split("@")[0]
        if device.startswith(("lo", "docker", "br-", "virbr", "veth", "cni", "flannel")):
            continue
        if devices and device not in devices:
            continue
        address = IPv4Address(fields[3].split("/")[0])
        if not (address.is_loopback or address.is_link_local or address.is_unspecified or address.is_multicast):
            candidates.add(str(address))
    if len(candidates) != 1:
        raise SystemExit(
            "无法唯一确定宿主机 IPv4，请检查 ip addr 和默认路由，或指定实际入口重新安装，"
            "例如 BISHENG_PUBLIC_ORIGIN=https://ai.example.com bash install.sh"
        )
    return candidates.pop()


def configure(config, port, explicit, routes, addresses):
    if not port.isdecimal() or not 1 <= int(port) <= 65535:
        raise SystemExit("BISHENG_FRONTEND_PORT 必须是 1 到 65535 的整数")
    if config.get("platform_auth") is None:
        config["platform_auth"] = {}
    auth = config["platform_auth"]
    if not isinstance(auth, dict):
        raise SystemExit("配置文件的 platform_auth 必须是映射")
    origin = explicit or auth.get("public_origin")
    allowed = auth.setdefault("allowed_browser_origins", [])
    if not origin:
        suffix = "" if int(port) == 80 else f":{int(port)}"
        origin = f"http://{host_ipv4(routes, addresses)}{suffix}"
        # 只有原厂默认的两个本地入口随 Web 端口调整，保留运维定制的允许列表。
        if allowed == ["http://localhost:3001", "http://127.0.0.1:3001"]:
            allowed[:] = [f"http://localhost{suffix}", f"http://127.0.0.1{suffix}"]

    try:
        settings = PlatformAuthSettings(public_origin=origin, allowed_browser_origins=allowed)
        parsed = urlsplit(settings.public_origin)
        if parsed.port == 0 or parsed.netloc.endswith(":"):
            raise ValueError
    except ValueError:
        raise SystemExit("登录来源必须是完整的 HTTP(S) 地址，不能含路径、用户信息或无效端口") from None
    # 浏览器发送的 Origin 使用小写主机名，且不含协议的默认端口。
    host = f"[{parsed.hostname}]" if ":" in parsed.hostname else parsed.hostname
    default_port = 443 if parsed.scheme == "https" else 80
    suffix = "" if parsed.port in (None, default_port) else f":{parsed.port}"
    origin = f"{parsed.scheme}://{host}{suffix}"
    auth["public_origin"] = origin
    if origin not in settings.allowed_browser_origins:
        allowed.append(origin)
    return origin


if __name__ == "__main__":
    yaml = YAML()
    yaml.preserve_quotes = True
    config = yaml.load(sys.stdin)
    origin = configure(config, *sys.argv[1:])
    yaml.dump(config, sys.stdout)
    print(f"首次部署，平台登录来源为 {origin}", file=sys.stderr)
