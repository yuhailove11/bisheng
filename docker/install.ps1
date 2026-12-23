Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptPath = Join-Path $PSScriptRoot "install.sh"

function Get-GitBash {
    $candidates = @(
        (Join-Path ${env:ProgramFiles} "Git\bin\bash.exe"),
        (Join-Path ${env:LOCALAPPDATA} "Programs\Git\bin\bash.exe")
    )
    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($null -ne $git) {
        $gitRoot = Split-Path (Split-Path $git.Source -Parent) -Parent
        $candidates += Join-Path $gitRoot "bin\bash.exe"
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }
    throw "未找到 Git Bash。请安装 Git for Windows 后重新执行 docker\install.ps1。"
}

function Wait-DockerLinuxEngine {
    try {
        $type = (& docker info --format '{{.OSType}}' 2>$null).Trim()
        if ($type -eq "linux") {
            return
        }
    } catch {
        # Docker Desktop 未运行时进入启动流程。
    }

    $desktop = Get-Command docker.exe -ErrorAction SilentlyContinue
    if ($null -eq $desktop) {
        throw "未找到 Docker CLI。请安装 Docker Desktop。"
    }
    & docker desktop start --detach | Out-Host
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        try {
            $type = (& docker info --format '{{.OSType}}' 2>$null).Trim()
            if ($type -eq "linux") {
                return
            }
        } catch {
            # 启动期间 Docker API 尚未就绪，继续等待下一次探测。
        }
        Start-Sleep -Seconds 2
    }
    throw "Docker Desktop Linux 引擎未在 60 秒内就绪。请先在 Docker Desktop 中启动 Linux 容器引擎。"
}

Wait-DockerLinuxEngine
$bash = Get-GitBash

# 使用 Git Bash 直接传递参数，避免 PowerShell 重新解释密码和路径。
& $bash $scriptPath @args
exit $LASTEXITCODE
