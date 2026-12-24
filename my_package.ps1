param([switch]$Validate, [switch]$Build, [string]$OutputRoot, [string]$ArchivePath, [string]$TargetArch = 'amd64', [string]$TargetDir = '/usr/local/yw_harness', [int]$WebPort = 3001, [string]$UpgradeServices = '')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
$DockerDir = Join-Path $Root 'docker'
$TemplateDir = Join-Path $Root 'tools\offline-package'

function Read-KeyValueFile {
    param([string]$Path)
    $result = [ordered]@{}
    if (-not (Test-Path -LiteralPath $Path)) { return $result }
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*#' -or $line -notmatch '^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { continue }
        $value = $Matches[2]
        if ($value.Length -ge 2 -and (($value.StartsWith("'") -and $value.EndsWith("'")) -or ($value.StartsWith('"') -and $value.EndsWith('"')))) { $value = $value.Substring(1, $value.Length - 2) }
        $result[$Matches[1]] = $value
    }
    return $result
}

function Write-Utf8File {
    param([string]$Path, [string]$Content)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Set-KeyValue {
    param([string]$Path, [string]$Key, [string]$Value)
    $lines = [System.Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $Path) {
        foreach ($line in [System.IO.File]::ReadAllLines($Path)) { $lines.Add($line) }
    }
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^\s*$([regex]::Escape($Key))=") {
            $lines[$i] = "$Key=$Value"
            $found = $true
        }
    }
    if (-not $found) { $lines.Add("$Key=$Value") }
    Write-Utf8File -Path $Path -Content (($lines -join "`n") + "`n")
}

function Invoke-DockerText {
    param([string[]]$Arguments)
    $output = & docker @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Docker 命令失败：docker $($Arguments -join ' ')`n$output" }
    return (($output | Out-String).Trim())
}

function Get-ImageMap {
    $source = Join-Path $DockerDir '.env'
    if (-not (Test-Path -LiteralPath $source)) { $source = Join-Path $DockerDir '.env.example' }
    $map = Read-KeyValueFile $source
    $example = Read-KeyValueFile (Join-Path $DockerDir '.env.example')
    foreach ($key in $example.Keys) {
        if ($key -match '_IMAGE$' -and -not $map.Contains($key)) { $map[$key] = $example[$key] }
    }
    $available = @(& docker image ls --format '{{.Repository}}:{{.Tag}}' 2>$null)
    if ($LASTEXITCODE -ne 0) { throw '无法读取本机 Docker 镜像列表' }
    $availableSet = @{}
    foreach ($ref in $available) { $availableSet[$ref] = $true }
    $result = [ordered]@{}
    foreach ($entry in $map.GetEnumerator()) {
        if ($entry.Key -match '_IMAGE$' -and $entry.Value -and $availableSet.ContainsKey($entry.Value)) { $result[$entry.Key] = $entry.Value }
    }
    return $result
}

function Get-Architecture {
    $value = Invoke-DockerText @('info', '--format', '{{.Architecture}}')
    if ($value -match 'amd64|x86_64') { return 'amd64' }
    if ($value -match 'arm64|aarch64') { return 'arm64' }
    throw "不支持的 Docker 架构：$value"
}

function Test-PortValue {
    param([string]$Name, [string]$Value, [hashtable]$Used)
    $port = 0
    if (-not [int]::TryParse($Value, [ref]$port) -or $port -lt 1 -or $port -gt 65535) { throw "$Name 端口必须是 1 到 65535 的整数" }
    if ($Used.ContainsKey($port)) { throw "端口 $port 同时用于 $Name 和 $($Used[$port])" }
    $Used[$port] = $Name
}

function Write-PackageCompose {
    param([string]$Path)
    # 只修改离线包副本，保留变量以便安装时读取目标机的 Web 端口。
    $skipPorts = $false
    $lines = foreach ($line in [System.IO.File]::ReadAllLines((Join-Path $DockerDir 'docker-compose.yml'))) {
        if ($line -match '^    ports:\s*$') {
            $skipPorts = $true
            continue
        }
        if ($skipPorts -and $line -match '^      - ') { continue }
        $skipPorts = $false
        $line
        if ($line -eq '  frontend:') {
            '    ports:'
            '      - "${BISHENG_FRONTEND_PORT:-3001}:3001"'
        }
    }
    if (@($lines -match '^\s*ports:').Count -ne 1) {
        throw '离线包端口配置异常，请检查 frontend 的 Web 端口映射'
    }
    Write-Utf8File $Path (($lines -join "`n") + "`n")
}

function Copy-DeploymentFiles {
    param([string]$Destination)
    $target = Join-Path $Destination 'docker'
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    foreach ($file in Get-ChildItem -LiteralPath $DockerDir -Recurse -File) {
        $relative = $file.FullName.Substring($DockerDir.Length).TrimStart('\','/')
        if ($relative -eq '.env' -or $relative -match '(^|[\\/])data([\\/]|$)' -or $relative -match '(^|[\\/])\.credential-security([\\/]|$)' -or $relative -match '(^|[\\/])mysql[\\/]data([\\/]|$)') { continue }
        $out = Join-Path $target $relative
        New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $out -Force
    }
}

function Normalize-ShellFiles {
    param([string]$Destination)
    foreach ($file in Get-ChildItem -LiteralPath $Destination -Recurse -File -Filter '*.sh') {
        $text = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
        $text = $text.Replace("`r`n", "`n").Replace("`r", "`n")
        Write-Utf8File -Path $file.FullName -Content $text
    }
}

function Compress-Gzip {
    param([string]$Source, [string]$Destination)
    $input = [System.IO.File]::OpenRead($Source)
    $output = [System.IO.File]::Create($Destination)
    try {
        $gzip = New-Object System.IO.Compression.GzipStream($output, [System.IO.Compression.CompressionMode]::Compress)
        try { $input.CopyTo($gzip) } finally { $gzip.Dispose() }
    } finally { $input.Dispose(); $output.Dispose() }
}

function Set-BuildStatus {
    param([int]$Percent, [string]$Message)
    if ($env:BISHENG_PACKAGE_STATUS) { Write-Utf8File $env:BISHENG_PACKAGE_STATUS ("{0}
{1}
" -f $Percent, $Message) }
}

function Get-BackendImageKey {
    param([System.Collections.IDictionary]$ImageMap)
    if (-not $ImageMap.Contains('BISHENG_BACKEND_IMAGE') -or -not $ImageMap['BISHENG_BACKEND_IMAGE']) {
        throw '未找到 BISHENG_BACKEND_IMAGE，无法保证内置管理员初始化'
    }
    return 'BISHENG_BACKEND_IMAGE'
}

function Test-DefaultAdminInImage {
    param([string]$Image)
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    try {
        & docker image inspect $Image *> $null
        if ($LASTEXITCODE -ne 0) { return $false }
        & docker run --rm --entrypoint sh $Image -c "grep -q 'DEFAULT_ADMIN_USERNAME' /app/bisheng/common/init_data.py && grep -q 'sysadmin' /app/bisheng/common/init_data.py && grep -q 'DEFAULT_ADMIN_PASSWORD' /app/bisheng/common/init_data.py && grep -q 'ywxx@123_admin' /app/bisheng/common/init_data.py" *> $null
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    return ($exitCode -eq 0)
}

function Ensure-DefaultAdminImage {
    param([System.Collections.IDictionary]$ImageMap)
    $key = Get-BackendImageKey $ImageMap
    $sourceImage = [string]$ImageMap[$key]
    if (Test-DefaultAdminInImage $sourceImage) { return }

    $sourceFile = Join-Path $Root 'src\backend\bisheng\common\init_data.py'
    if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) {
        throw "当前后端镜像缺少内置管理员初始化，且找不到源码文件：$sourceFile"
    }
    $hash = (Get-FileHash -LiteralPath $sourceFile -Algorithm SHA256).Hash.Substring(0, 12).ToLowerInvariant()
    $patchedImage = "$sourceImage-offline-admin-$hash"
    if (-not (Test-DefaultAdminInImage $patchedImage)) {
        $dockerfile = Join-Path ([System.IO.Path]::GetTempPath()) ('bisheng-admin-' + [guid]::NewGuid().ToString('N') + '.Dockerfile')
        try {
            Write-Utf8File $dockerfile ("FROM $sourceImage`nCOPY bisheng/common/init_data.py /app/bisheng/common/init_data.py`n")
            Set-BuildStatus 22 '当前后端镜像缺少管理员初始化，正在叠加本机源码'
            & docker build --pull=false --file $dockerfile --tag $patchedImage (Join-Path $Root 'src\backend')
            if ($LASTEXITCODE -ne 0) { throw '生成带管理员初始化的后端镜像失败' }
        } finally {
            Remove-Item -LiteralPath $dockerfile -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not (Test-DefaultAdminInImage $patchedImage)) {
        throw "后端镜像仍缺少管理员初始化代码：$patchedImage"
    }
    $ImageMap[$key] = $patchedImage
}

function New-Package {
    param([string]$OutputRoot, [string]$TargetArch, [string]$TargetDir, [int]$WebPort, [string]$UpgradeServices)
    $OutputRootFull = [System.IO.Path]::GetFullPath($OutputRoot)
    Set-BuildStatus 5 '检查 Docker 与输出目录'
    if (-not (Test-Path -LiteralPath $TemplateDir)) { throw "缺少离线包脚本目录：$TemplateDir" }
    if ((Test-Path -LiteralPath $OutputRoot) -and (Get-ChildItem -LiteralPath $OutputRoot -Force | Measure-Object).Count -gt 0) { throw "输出目录非空，请选择新目录：$OutputRoot" }
    Invoke-DockerText @('info') | Out-Null
    if (Test-Path -LiteralPath (Join-Path $DockerDir '.env')) {
        if ((& docker compose version 2>$null) -and $LASTEXITCODE -eq 0) {
            & docker compose --env-file (Join-Path $DockerDir '.env') -f (Join-Path $DockerDir 'docker-compose.yml') config --quiet
            if ($LASTEXITCODE -ne 0) { throw '当前 Compose 配置校验失败，请先修复 docker/.env 和 docker/docker-compose.yml' }
        } elseif (Get-Command docker-compose -ErrorAction SilentlyContinue) {
            & docker-compose --env-file (Join-Path $DockerDir '.env') -f (Join-Path $DockerDir 'docker-compose.yml') config --quiet
            if ($LASTEXITCODE -ne 0) { throw '当前 Compose 配置校验失败，请先修复 docker/.env 和 docker/docker-compose.yml' }
        } else { throw '未找到 docker compose 或 docker-compose' }
    }
    Set-BuildStatus 15 '检查 Compose 配置与本地镜像'
    $imageMap = Get-ImageMap
    if ($imageMap.Count -eq 0) { throw '未找到任何镜像配置' }
    if (-not $UpgradeServices) { Ensure-DefaultAdminImage $imageMap }
    $refs = [System.Collections.Generic.List[string]]::new()
    foreach ($entry in $imageMap.GetEnumerator()) {
        $imageArch = Invoke-DockerText @('image','inspect','--format','{{.Architecture}}',$entry.Value)
        $normalizedImageArch = if ($imageArch -match 'amd64|x86_64') { 'amd64' } elseif ($imageArch -match 'arm64|aarch64') { 'arm64' } else { $imageArch }
        if ($normalizedImageArch -ne $TargetArch) { throw "$($entry.Key) 镜像架构 $normalizedImageArch 与目标架构 $TargetArch 不一致" }
        $refs.Add($entry.Value)
    }
    Set-BuildStatus 30 ("复制部署文件，准备打包 {0} 个镜像" -f $refs.Count)
    New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    Copy-DeploymentFiles $OutputRoot
    $entryScripts = if ($UpgradeServices) { @('upgrade.sh', 'verify-upgrade.sh') } else { @('install.sh', 'verify-install.sh') }
    foreach ($scriptName in $entryScripts) {
        Copy-Item -LiteralPath (Join-Path $TemplateDir $scriptName) -Destination $OutputRoot -Force
    }
    Normalize-ShellFiles $OutputRoot
    $metadataDir = Join-Path $OutputRoot 'metadata'
    $imagesDir = Join-Path $OutputRoot 'images'
    New-Item -ItemType Directory -Path $metadataDir,$imagesDir -Force | Out-Null
    if ($UpgradeServices) { Write-Utf8File (Join-Path $metadataDir 'upgrade-components.txt') "$UpgradeServices`n" }
    Write-Utf8File (Join-Path $metadataDir 'deploy-target.txt') "$TargetDir`n"
    if ($UpgradeServices) {
        $instructions = @'
BiSheng 离线升级包使用说明

解压后在包根目录执行：bash upgrade.sh --services frontend
可替换为 backend、frontend、mysql、openfga、redis、elasticsearch、minio、milvus、sandbox、gateway、ft、app-runtime 或 all。

部署目录可通过 --target-dir 修改，升级时沿用目标机端口、凭据和数据卷。
升级 backend 或 all 时，还必须按维护流程提供 --confirm-store-id 和 --operator-id。
'@
    } else {
        $instructions = @'
BiSheng 离线安装包使用说明

安装包仅发布 Web 端口，后端和中间件通过 Docker 内部网络通信。
解压后在包根目录执行：bash install.sh
部署目录可通过 --target-dir 修改，默认目录为 /usr/local/yw_harness。
首次安装自动使用 Linux 宿主机 IPv4 和 Web 端口配置登录来源。使用域名、HTTPS 或需指定网卡时，请在首次安装时指定实际入口，例如
BISHENG_PUBLIC_ORIGIN=https://ai.example.com bash install.sh
只填协议、主机和对外端口，不带 /onboarding 等路径。

首次登录管理员账号：sysadmin
首次登录管理员密码：ywxx@123_admin
首次登录后请立即修改管理员密码。
'@
    }
    Write-Utf8File (Join-Path $metadataDir '使用说明.txt') $instructions
    $packageEnv = Join-Path $OutputRoot 'docker\.env'
    Copy-Item -LiteralPath (Join-Path $DockerDir '.env.example') -Destination $packageEnv -Force
    foreach ($entry in $imageMap.GetEnumerator()) { Set-KeyValue $packageEnv $entry.Key $entry.Value }
    Set-KeyValue $packageEnv 'CR_REGISTRY_USERNAME' ''
    Set-KeyValue $packageEnv 'CR_REGISTRY_PASSWORD' ''
    Set-KeyValue $packageEnv 'BISHENG_FRONTEND_PORT' "$WebPort"
    Set-KeyValue $packageEnv 'BISHENG_DOCKER_PLATFORM' 'linux'
    if ($UpgradeServices -eq '') {
        $bootstrapFile = Join-Path $OutputRoot 'docker\secrets\bootstrap.env'
        if (-not (Test-Path -LiteralPath $bootstrapFile -PathType Leaf)) { throw '安装包缺少 docker/secrets/bootstrap.env，无法自动读取首次部署密码' }
        Set-KeyValue $packageEnv 'BISHENG_CREDENTIAL_VALUES_FILE' './secrets/bootstrap.env'
    }
    $compose = Join-Path $OutputRoot 'docker\docker-compose.yml'
    Write-PackageCompose $compose
    $imageTar = Join-Path $OutputRoot 'images.tar'
    Set-BuildStatus 40 '正在导出 Docker 镜像，镜像较大时需要一些时间'
    & docker save -o $imageTar @($refs | Select-Object -Unique)
    if ($LASTEXITCODE -ne 0) { throw 'docker save 失败' }
    Set-BuildStatus 75 '正在压缩镜像归档'
    $imageArchive = Join-Path $imagesDir 'images.tar.gz'
    Compress-Gzip $imageTar $imageArchive
    Remove-Item -LiteralPath $imageTar -Force
    Set-BuildStatus 90 '正在生成清单与 SHA-256 校验文件'
    $manifest = [ordered]@{ schema_version = 1; product = 'bisheng'; arch = $TargetArch; generated_at = [DateTime]::UtcNow.ToString('o'); files = @(@{ name = 'images.tar.gz'; path = 'images/images.tar.gz'; component = 'base'; size = (Get-Item $imageArchive).Length; sha256 = (Get-FileHash $imageArchive -Algorithm SHA256).Hash.ToLowerInvariant() }); images = @($imageMap.GetEnumerator() | ForEach-Object { @{ env = $_.Key; ref = $_.Value } }) }
    Write-Utf8File (Join-Path $metadataDir 'manifest.json') (($manifest | ConvertTo-Json -Depth 8) + "`n")
    $checks = foreach ($file in Get-ChildItem -LiteralPath $OutputRoot -Recurse -File | Where-Object { $_.FullName -ne (Join-Path $metadataDir 'SHA256SUMS') }) { $relative = $file.FullName.Substring($OutputRootFull.Length).TrimStart('\','/').Replace('\','/'); "$((Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $relative" }
    Write-Utf8File (Join-Path $metadataDir 'SHA256SUMS') (($checks -join "`n") + "`n")
    return $OutputRoot
}

if ($Build) {
    try {
        New-Package $OutputRoot $TargetArch $TargetDir $WebPort $UpgradeServices | Out-Null
        if (-not $ArchivePath) { throw '缺少最终归档路径' }
        $tar = Get-Command tar.exe -ErrorAction Stop
        Set-BuildStatus 95 '正在生成 Linux 可解压的 tar.gz 交付包'
        $packageParent = Split-Path -Parent $OutputRoot
        $packageName = Split-Path -Leaf $OutputRoot
        & $tar.Source -czf $ArchivePath -C $packageParent $packageName
        if ($LASTEXITCODE -ne 0) { throw '创建 tar.gz 交付包失败' }
        Remove-Item -LiteralPath $OutputRoot -Recurse -Force
        Set-BuildStatus 100 '完成'
        exit 0
    } catch { Set-BuildStatus 100 ("失败：{0}" -f $_.Exception.Message); [Console]::Error.WriteLine($_.Exception.ToString()); exit 1 }
}

if ($Validate) {
    $images = Get-ImageMap
    $backendAdminReady = $false
    if ($images.Contains('BISHENG_BACKEND_IMAGE')) {
        $backendAdminReady = Test-DefaultAdminInImage ([string]$images['BISHENG_BACKEND_IMAGE'])
    }
    $temp = Join-Path ([System.IO.Path]::GetTempPath()) ('bisheng-package-env-' + [guid]::NewGuid().ToString('N'))
    try {
        Set-KeyValue $temp 'BISHENG_FRONTEND_PORT' '3001'
        if ((Read-KeyValueFile $temp)['BISHENG_FRONTEND_PORT'] -ne '3001') { throw '环境变量写入自检失败' }
        Write-PackageCompose $temp
    } finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    Write-Output ("已读取镜像配置：{0} 项" -f $images.Count)
    Write-Output ("后端镜像内置管理员初始化：{0}" -f $(if ($backendAdminReady) { '是' } else { '否，制作安装包时会叠加当前源码' }))
    Write-Output '默认管理员：sysadmin / ywxx@123_admin'
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = 'BiSheng 离线打包与升级工具'
$form.Size = New-Object System.Drawing.Size(700, 640)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
$mode = New-Object System.Windows.Forms.ComboBox
$mode.Items.AddRange(@('制作离线安装包','制作离线升级包'))
$mode.SelectedIndex = 0
$mode.Location = New-Object System.Drawing.Point(180, 25); $mode.Width = 430
$form.Controls.Add($mode)
$controls = @{}
function Add-Input { param([string]$Label,[string]$Name,[string]$Value,[int]$Y)
    $l = New-Object System.Windows.Forms.Label; $l.Text = $Label; $l.Location = New-Object System.Drawing.Point(40,$Y); $l.AutoSize = $true; $form.Controls.Add($l)
    $t = New-Object System.Windows.Forms.TextBox; $t.Name = $Name; $t.Text = $Value; $t.Location = New-Object System.Drawing.Point(180,($Y - 4)); $t.Width = 430; $form.Controls.Add($t); $controls[$Name] = $t
}
Add-Input '输出目录' 'output' (Join-Path $Root 'offline-package') 75
$controls['output'].Width = 300
$selectOutput = New-Object System.Windows.Forms.Button
$selectOutput.Text = '选择…'
$selectOutput.Location = New-Object System.Drawing.Point(490, 71)
$selectOutput.Width = 75
$form.Controls.Add($selectOutput)
$selectOutput.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = '选择离线包输出目录'
    $dialog.SelectedPath = $controls['output'].Text
    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $controls['output'].Text = $dialog.SelectedPath }
})
$openOutput = New-Object System.Windows.Forms.Button
$openOutput.Text = '打开'
$openOutput.Location = New-Object System.Drawing.Point(575, 71)
$openOutput.Width = 65
$form.Controls.Add($openOutput)
$openOutput.Add_Click({
    $path = [Environment]::ExpandEnvironmentVariables($controls['output'].Text)
    if (-not (Test-Path -LiteralPath $path -PathType Container)) {
        [System.Windows.Forms.MessageBox]::Show('输出目录尚不存在。打包完成后会自动创建。', '提示', 'OK', 'Information')
        return
    }
    Start-Process explorer.exe -ArgumentList ('"' + (Resolve-Path -LiteralPath $path).Path + '"')
})
Add-Input '目标部署目录' 'target' '/usr/local/yw_harness' 125
 $archLabel = New-Object System.Windows.Forms.Label; $archLabel.Text = '目标架构'; $archLabel.Location = New-Object System.Drawing.Point(40,171); $archLabel.AutoSize = $true; $form.Controls.Add($archLabel)
$archSelect = New-Object System.Windows.Forms.ComboBox
$archSelect.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$archSelect.Items.AddRange(@('amd64','arm64'))
$archSelect.SelectedItem = 'amd64'
$archSelect.Location = New-Object System.Drawing.Point(180,171); $archSelect.Width = 430; $form.Controls.Add($archSelect)
Add-Input 'Web 宿主机端口' 'web' '3001' 225
$servicePanel = New-Object System.Windows.Forms.FlowLayoutPanel; $servicePanel.Location = New-Object System.Drawing.Point(180,285); $servicePanel.Size = New-Object System.Drawing.Size(470,100); $servicePanel.Visible = $false; $form.Controls.Add($servicePanel)
$serviceChecks = @{}
foreach ($name in @('backend','frontend','mysql','openfga','redis','elasticsearch','minio','milvus','sandbox','gateway','app-runtime','ft')) {
    $check = New-Object System.Windows.Forms.CheckBox; $check.Text = $name; $check.Checked = $true; $check.AutoSize = $true; $servicePanel.Controls.Add($check); $serviceChecks[$name] = $check
}
$hint = New-Object System.Windows.Forms.Label; $hint.Text = '安装包会校验并内置管理员 sysadmin。默认密码见包内使用说明，首次登录后请立即修改。升级时端口沿用目标机配置。'; $hint.Location = New-Object System.Drawing.Point(40,400); $hint.AutoSize = $true; $form.Controls.Add($hint)
$progressText = New-Object System.Windows.Forms.Label; $progressText.Text = '就绪'; $progressText.Location = New-Object System.Drawing.Point(40,430); $progressText.Size = New-Object System.Drawing.Size(600,24); $form.Controls.Add($progressText)
$progress = New-Object System.Windows.Forms.ProgressBar; $progress.Location = New-Object System.Drawing.Point(40,460); $progress.Size = New-Object System.Drawing.Size(600,22); $progress.Maximum = 100; $form.Controls.Add($progress)
$logBox = New-Object System.Windows.Forms.TextBox; $logBox.Location = New-Object System.Drawing.Point(40,490); $logBox.Size = New-Object System.Drawing.Size(600,58); $logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'; $form.Controls.Add($logBox)
$run = New-Object System.Windows.Forms.Button; $run.Text = '开始'; $run.Location = New-Object System.Drawing.Point(180,565); $run.Width = 120; $form.Controls.Add($run)
$close = New-Object System.Windows.Forms.Button; $close.Text = '关闭'; $close.Location = New-Object System.Drawing.Point(330,565); $close.Width = 120; $form.Controls.Add($close)
$mode.Add_SelectedIndexChanged({
    $upgradeMode = $mode.SelectedIndex -eq 1
    $servicePanel.Visible = $upgradeMode
    $controls['web'].Enabled = -not $upgradeMode
})
$close.Add_Click({ $form.Close() })
$buildTimer = New-Object System.Windows.Forms.Timer
$buildTimer.Interval = 500
$buildTimer.Add_Tick({
    if (-not $script:buildProcess) { return }
    if (Test-Path -LiteralPath $script:statusPath) {
        $status = [System.IO.File]::ReadAllLines($script:statusPath)
        if ($status.Count -gt 0 -and $status[0] -match '^\d+$') { $progress.Value = [Math]::Min(100,[Math]::Max(0,[int]$status[0])) }
        if ($status.Count -gt 1 -and $status[1] -ne $progressText.Text) {
            $progressText.Text = $status[1]
            $logBox.AppendText(($status[1] + [Environment]::NewLine))
        }
    }
    if ($script:buildProcess.HasExited) {
        $buildTimer.Stop()
        $run.Enabled = $true
        $close.Enabled = $true
        if ($script:buildProcess.ExitCode -eq 0) {
            $progress.Value = 100
            Start-Process explorer.exe -ArgumentList ('"' + (Split-Path -Parent $script:buildOutput) + '"')
            [System.Windows.Forms.MessageBox]::Show("离线包已生成：`n$script:buildOutput", '完成', 'OK', 'Information')
        } else {
            [System.Windows.Forms.MessageBox]::Show("打包失败。`n$($logBox.Text)", '失败', 'OK', 'Error')
        }
        Remove-Item -LiteralPath $script:statusPath -Force -ErrorAction SilentlyContinue
    }
})
$run.Add_Click({
    try {
        $used = @{}
        Test-PortValue 'Web' $controls['web'].Text $used
        $arch = [string]$archSelect.SelectedItem
        $out = [Environment]::ExpandEnvironmentVariables($controls['output'].Text)
        $engineArch = Get-Architecture
        if ($arch -ne $engineArch) { throw "当前 Docker Engine 架构为 $engineArch，只能制作 $engineArch 包；跨架构镜像需要另外准备" }
        $services = ''
        if ($mode.SelectedIndex -eq 1) {
            $services = (($serviceChecks.GetEnumerator() | Where-Object { $_.Value.Checked } | ForEach-Object { $_.Key }) -join ',')
            if (-not $services) { throw '升级包至少选择一个组件组' }
        }
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        $prefix = if ($mode.SelectedIndex -eq 0) { 'install-yw-harness-' } else { 'update-yw-harness-' }
        $packageName = $prefix + (Get-Date -Format 'yyyyMMddHHmmss')
        $archive = Join-Path $out ($packageName + '.tar.gz')
        $stage = Join-Path $out $packageName
        $script:buildOutput = $archive
        $script:statusPath = Join-Path ([System.IO.Path]::GetTempPath()) ('bisheng-package-status-' + [guid]::NewGuid().ToString('N') + '.txt')
        $script:buildProcess = New-Object System.Diagnostics.Process
        $script:buildProcess.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
        $script:buildProcess.StartInfo.FileName = 'powershell.exe'
        $script:buildProcess.StartInfo.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Build -OutputRoot "' + $stage + '" -ArchivePath "' + $archive + '" -TargetArch ' + $arch + ' -TargetDir "' + $controls['target'].Text + '" -WebPort ' + $controls['web'].Text + ' -UpgradeServices "' + $services + '"'
        $script:buildProcess.StartInfo.UseShellExecute = $false
        $script:buildProcess.StartInfo.CreateNoWindow = $true
        $script:buildProcess.StartInfo.EnvironmentVariables['BISHENG_PACKAGE_STATUS'] = $script:statusPath
        $script:buildProcess.Start() | Out-Null
        $run.Enabled = $false
        $close.Enabled = $false
        $progress.Value = 0
        $progressText.Text = '启动打包任务'
        $logBox.Clear()
        $logBox.AppendText("输出目录：$out`r`n")
        $buildTimer.Start()
    } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '失败', 'OK', 'Error') }
})
[void]$form.ShowDialog()
