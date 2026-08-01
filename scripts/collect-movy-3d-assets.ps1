[CmdletBinding()]
param(
    [string]$LibraryRoot = 'G:\movy动画素材库',
    [int]$KenneyLimit = 50,
    [int]$PolyHavenLimit = 34,
    [switch]$SkipKenney,
    [switch]$SkipPolyHaven
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:RunStartedAt = (Get-Date).ToUniversalTime().ToString('o')
$script:RunId = [Guid]::NewGuid().ToString('N')
$script:Records = New-Object System.Collections.Generic.List[object]
$script:Failures = New-Object System.Collections.Generic.List[object]
$script:Duplicates = New-Object System.Collections.Generic.List[object]
$script:SearchLog = New-Object System.Collections.Generic.List[object]
$script:DeletedArchives = New-Object System.Collections.Generic.List[object]
$script:ContentHashIndex = @{}
$script:SourceIdIndex = @{}
$script:HardLinkSupported = $false
$script:ModelExtensions = @('.glb', '.gltf', '.fbx', '.obj', '.blend', '.dae', '.stl', '.usd', '.usda', '.usdc')
$script:ContentExtensions = @('.glb', '.gltf', '.bin', '.fbx', '.obj', '.mtl', '.blend', '.dae', '.stl', '.usd', '.usda', '.usdc', '.png', '.jpg', '.jpeg', '.tga', '.webp', '.exr', '.dds', '.ktx', '.ktx2', '.bmp', '.hdr')

function New-Directory {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    return (Resolve-Path -LiteralPath $Path).Path
}

function Write-Utf8File {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Directory -Path $parent | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Content, [System.Text.UTF8Encoding]::new($false))
}

function Write-JsonFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$Value,
        [int]$Depth = 12
    )
    Write-Utf8File -Path $Path -Content ($Value | ConvertTo-Json -Depth $Depth)
}

function Get-WebText {
    param([Parameter(Mandatory)][string]$Url)
    return (Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 60 -MaximumRedirection 8 -Headers @{ 'User-Agent' = 'MovyAssetLibraryCollector/1.0 (local asset library)' }).Content
}

function Download-File {
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][string]$Destination
    )

    $parent = Split-Path -Parent $Destination
    New-Directory -Path $parent | Out-Null
    $partial = "$Destination.partial"
    if (Test-Path -LiteralPath $partial) {
        Remove-Item -LiteralPath $partial -Force
    }

    & curl.exe --fail --location --retry 3 --retry-delay 2 --connect-timeout 45 --silent --show-error --user-agent 'MovyAssetLibraryCollector/1.0 (local asset library)' --output $partial $Url
    if ($LASTEXITCODE -ne 0) {
        throw "下载失败，curl 退出码：$LASTEXITCODE；URL：$Url"
    }
    if (-not (Test-Path -LiteralPath $partial) -or (Get-Item -LiteralPath $partial).Length -le 0) {
        throw "下载结果为空：$Url"
    }
    Move-Item -LiteralPath $partial -Destination $Destination -Force
}

function Test-SafeRelativePath {
    param([Parameter(Mandatory)][string]$RelativePath)
    if ([string]::IsNullOrWhiteSpace($RelativePath) -or
        [System.IO.Path]::IsPathRooted($RelativePath) -or
        $RelativePath -match '^[A-Za-z]:' -or
        $RelativePath -match '(^|[\\/])\.\.([\\/]|$)') {
        throw "不安全的相对路径：$RelativePath"
    }
}

function Get-SafeChildPath {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RelativePath
    )
    Test-SafeRelativePath -RelativePath $RelativePath
    $rootFull = [System.IO.Path]::GetFullPath($Root)
    $separator = [System.IO.Path]::DirectorySeparatorChar
    if (-not $rootFull.EndsWith($separator)) { $rootFull += $separator }
    $relativeNative = $RelativePath.Replace('/', $separator).Replace('\', $separator)
    $candidate = [System.IO.Path]::GetFullPath((Join-Path $Root $relativeNative))
    if (-not $candidate.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "路径逃逸被拦截：$RelativePath"
    }
    return $candidate
}

function Test-ZipArchiveSafe {
    param(
        [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][string]$Destination,
        [long]$MaximumExpandedBytes = 20GB,
        [int]$MaximumEntries = 100000
    )

    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        if ($archive.Entries.Count -gt $MaximumEntries) {
            throw "压缩包条目数超出限制：$($archive.Entries.Count)"
        }
        [long]$expandedBytes = 0
        foreach ($entry in $archive.Entries) {
            Test-SafeRelativePath -RelativePath $entry.FullName
            [void](Get-SafeChildPath -Root $Destination -RelativePath $entry.FullName)
            $expandedBytes += $entry.Length
            if ($expandedBytes -gt $MaximumExpandedBytes) {
                throw "压缩包解压总量超出限制：$expandedBytes"
            }
            if ($entry.Length -gt 0 -and $entry.CompressedLength -gt 0 -and ($entry.Length / $entry.CompressedLength) -gt 1000) {
                throw "压缩包存在异常压缩比：$($entry.FullName)"
            }
        }
        return [pscustomobject]@{
            条目数 = $archive.Entries.Count
            解压总字节数 = $expandedBytes
        }
    } finally {
        $archive.Dispose()
    }
}

function Expand-VerifiedZip {
    param(
        [Parameter(Mandatory)][string]$ZipPath,
        [Parameter(Mandatory)][string]$Destination
    )
    New-Directory -Path $Destination | Out-Null
    $null = Test-ZipArchiveSafe -ZipPath $ZipPath -Destination $Destination
    [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $Destination)
}

function Get-DirectoryContentHash {
    param([Parameter(Mandatory)][string]$Path)
    $files = Get-ChildItem -LiteralPath $Path -File -Recurse | Sort-Object FullName
    $lines = foreach ($file in $files) {
        $relative = $file.FullName.Substring($Path.TrimEnd('\').Length).TrimStart('\')
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        "$relative|$hash"
    }
    $text = [string]::Join("`n", $lines)
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Resolve-LocalReference {
    param(
        [Parameter(Mandatory)][string]$BaseDirectory,
        [Parameter(Mandatory)][string]$Reference
    )
    if ($Reference -match '^(data:|https?:|file:)') { return $null }
    $decoded = [System.Uri]::UnescapeDataString(($Reference -split '#')[0])
    try {
        return Get-SafeChildPath -Root $BaseDirectory -RelativePath $decoded
    } catch {
        return $null
    }
}

function Test-GlbFile {
    param([Parameter(Mandatory)][string]$Path)
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        if ($stream.Length -lt 12) { return 'GLB 文件长度小于 12 字节' }
        $bytes = New-Object byte[] 12
        [void]$stream.Read($bytes, 0, 12)
        $magic = [System.BitConverter]::ToUInt32($bytes, 0)
        $version = [System.BitConverter]::ToUInt32($bytes, 4)
        $declaredLength = [System.BitConverter]::ToUInt32($bytes, 8)
        if ($magic -ne 0x46546C67) { return 'GLB 魔数无效' }
        if ($version -ne 2) { return "GLB 版本不是 2：$version" }
        if ($declaredLength -ne $stream.Length) { return "GLB 声明长度与实际长度不一致：$declaredLength / $($stream.Length)" }
        return $null
    } finally {
        $stream.Dispose()
    }
}

function Test-GltfFile {
    param([Parameter(Mandatory)][string]$Path)
    $errors = New-Object System.Collections.Generic.List[string]
    try {
        $data = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return @("无法解析 glTF JSON：$($_.Exception.Message)")
    }
    $dir = Split-Path -Parent $Path
    $references = New-Object System.Collections.Generic.List[string]
    $buffers = if ($data.PSObject.Properties['buffers']) { @($data.buffers) } else { @() }
    $images = if ($data.PSObject.Properties['images']) { @($data.images) } else { @() }
    foreach ($buffer in $buffers) {
        if ($null -ne $buffer -and $buffer.uri) { $references.Add([string]$buffer.uri) }
    }
    foreach ($image in $images) {
        if ($null -ne $image -and $image.uri) { $references.Add([string]$image.uri) }
    }
    foreach ($reference in $references) {
        if ($reference -match '^data:') { continue }
        if ($reference -match '^https?:') {
            $errors.Add("glTF 包含外部网络依赖，无法离线验证：$reference")
            continue
        }
        $candidate = Resolve-LocalReference -BaseDirectory $dir -Reference $reference
        if ($null -eq $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            $errors.Add("缺少 glTF 配套文件：$reference")
        }
    }
    return $errors.ToArray()
}

function Test-ObjFile {
    param([Parameter(Mandatory)][string]$Path)
    $errors = New-Object System.Collections.Generic.List[string]
    $dir = Split-Path -Parent $Path
    $mtlPaths = New-Object System.Collections.Generic.List[string]
    foreach ($line in Get-Content -LiteralPath $Path -Encoding UTF8) {
        if ($line -match '^\s*mtllib\s+(.+?)\s*$') {
            $mtlName = $Matches[1].Trim('"')
            $candidate = Resolve-LocalReference -BaseDirectory $dir -Reference $mtlName
            if ($null -eq $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                $errors.Add("缺少 OBJ 材质文件：$mtlName")
            } else {
                $mtlPaths.Add($candidate)
            }
        }
    }
    foreach ($mtlPath in ($mtlPaths | Select-Object -Unique)) {
        foreach ($line in Get-Content -LiteralPath $mtlPath -Encoding UTF8) {
            if ($line -match '^\s*map_[A-Za-z0-9_]+\s+(.+?)\s*$' -or $line -match '^\s*bump\s+(.+?)\s*$') {
                $raw = $Matches[1].Trim()
                if ($raw -match '"([^"]+)"\s*$') { $textureName = $Matches[1] }
                else { $textureName = ($raw -split '\s+')[-1] }
                $candidate = Resolve-LocalReference -BaseDirectory (Split-Path -Parent $mtlPath) -Reference $textureName
                if ($null -eq $candidate -or -not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                    $errors.Add("缺少 OBJ 贴图：$textureName")
                }
            }
        }
    }
    return $errors.ToArray()
}

function Test-ModelFile {
    param([Parameter(Mandatory)][System.IO.FileInfo]$File)
    $extension = $File.Extension.ToLowerInvariant()
    switch ($extension) {
        '.glb' {
            $error = Test-GlbFile -Path $File.FullName
            return @($error | Where-Object { $_ })
        }
        '.gltf' { return @(Test-GltfFile -Path $File.FullName) }
        '.obj' { return @(Test-ObjFile -Path $File.FullName) }
        '.blend' {
            $bytes = [System.IO.File]::ReadAllBytes($File.FullName)
            if ($bytes.Length -lt 7 -or [System.Text.Encoding]::ASCII.GetString($bytes, 0, 7) -ne 'BLENDER') {
                return @('BLEND 文件头无效')
            }
            return @()
        }
        '.fbx' {
            $stream = [System.IO.File]::OpenRead($File.FullName)
            try {
                $take = [Math]::Min([int64]4096, $stream.Length)
                $bytes = New-Object byte[] $take
                [void]$stream.Read($bytes, 0, $take)
                $head = [System.Text.Encoding]::ASCII.GetString($bytes)
                if ($head -notmatch 'Kaydara FBX Binary|FBXHeaderExtension|; FBX') { return @('FBX 文件头无效') }
                return @()
            } finally { $stream.Dispose() }
        }
        '.dae' {
            $head = Get-Content -LiteralPath $File.FullName -Raw -Encoding UTF8
            if ($head -notmatch '<COLLADA') { return @('DAE/COLLADA 根元素缺失') }
            return @()
        }
        '.stl' {
            if ($File.Length -lt 84) { return @('STL 文件长度异常') }
            return @()
        }
        default { return @() }
    }
}

function Test-AssetCompleteness {
    param([Parameter(Mandatory)][string]$Path)
    $models = @(Get-ChildItem -LiteralPath $Path -File -Recurse | Where-Object { $script:ModelExtensions -contains $_.Extension.ToLowerInvariant() })
    $details = New-Object System.Collections.Generic.List[object]
    $issues = New-Object System.Collections.Generic.List[string]
    foreach ($model in $models) {
        $modelErrors = @((Test-ModelFile -File $model) | Where-Object { $_ })
        foreach ($error in $modelErrors) { $issues.Add("$($model.FullName.Substring($Path.Length).TrimStart('\'))：$error") }
        $details.Add([pscustomobject]@{
            路径 = $model.FullName.Substring($Path.Length).TrimStart('\')
            格式 = $model.Extension.TrimStart('.').ToUpperInvariant()
            字节数 = $model.Length
            SHA256 = (Get-FileHash -LiteralPath $model.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            结果 = if ($modelErrors.Count -eq 0) { '通过' } else { '失败' }
            问题 = @($modelErrors)
        })
    }
    return [pscustomobject]@{
        结果 = if ($models.Count -gt 0 -and $issues.Count -eq 0) { '通过' } else { '失败' }
        模型文件数 = $models.Count
        模型 = $details.ToArray()
        问题 = $issues.ToArray()
        校验范围 = '文件结构、格式文件头、glTF 外部 buffer/贴图、OBJ MTL/贴图引用；不替代 DCC 软件渲染测试。'
    }
}

function Get-KenneyCategory {
    param([Parameter(Mandatory)][string]$Slug)
    if ($Slug -match '^3d-road-tiles$|^car-kit$|^city-kit-roads$|^racing-kit$|^train-kit$') { return '道路与交通' }
    if ($Slug -match '^pirate-kit$|^watercraft-kit$') { return '海洋与航海' }
    if ($Slug -match 'animated-characters|blocky-characters|cube-pets|mini-characters') { return '角色与生物' }
    if ($Slug -match '^blaster-kit$') { return '武器与战斗' }
    if ($Slug -match '^brick-kit$|^toy-car-kit$') { return '玩具与积木' }
    if ($Slug -match '^building-kit$|^city-kit-commercial$|^city-kit-industrial$|^city-kit-suburban$|^modular-buildings$|^retro-urban-kit$') { return '城市与建筑' }
    if ($Slug -match '^castle-kit$|^fantasy-town-kit$|^graveyard-kit$|^mini-arena$|^mini-dungeon$|^modular-dungeon-kit$|^retro-fantasy-kit$|^tower-defense-kit$') { return '奇幻与历史' }
    if ($Slug -match '^modular-space-kit$|^space-kit$|^space-station-kit$') { return '科幻与太空' }
    if ($Slug -match '^hexagon-kit$|^mini-forest$|^modular-cave-kit$|^nature-kit$|^survival-kit$') { return '自然与地形' }
    if ($Slug -match '^factory-kit$') { return '工业与生产' }
    if ($Slug -match '^food-kit$|^furniture-kit$|^mini-market$') { return '室内与生活' }
    if ($Slug -match '^holiday-kit$') { return '节日与装饰' }
    if ($Slug -match '^coaster-kit$|^marble-kit$|^mini-arcade$|^minigolf-kit$|^mini-skate$') { return '游乐与运动' }
    if ($Slug -match '^platformer-kit$|^prototype-kit$') { return '关卡与原型' }
    return '综合资源'
}

function Get-PolyHavenCategory {
    param(
        [Parameter(Mandatory)][string]$Name,
        $Info
    )
    $tags = ((@($Info.categories) + @($Info.tags) + @($Name)) -join ' ').ToLowerInvariant()
    if ($tags -match '\b(chair|table|bed|cabinet|commode|sofa|furniture)\b') { return '家具与室内' }
    if ($tags -match '\b(barrel|drill|tool|industrial|machine|cash)\b') { return '工业与机械' }
    if ($tags -match '\b(food|cheese|kitchen)\b') { return '食物与日常' }
    if ($tags -match '\b(camera|console|electronics)\b') { return '电子设备' }
    return '道具与日常'
}

function Get-ExistingContentHashIndex {
    param([Parameter(Mandatory)][string]$Root)
    Get-ChildItem -LiteralPath $Root -Filter '来源与许可证信息.json' -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
        try {
            $metadata = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($metadata.内容SHA256 -and $metadata.目录) {
                $script:ContentHashIndex[[string]$metadata.内容SHA256] = [string]$metadata.目录
            }
            if ($metadata.来源标识 -and $metadata.目录) {
                $script:SourceIdIndex[[string]$metadata.来源标识] = $metadata
            }
        } catch {
            Write-Warning "忽略无法读取的元数据：$($_.FullName)"
        }
    }
}

function Test-HardLinkSupport {
    param([Parameter(Mandatory)][string]$Root)
    $probeRoot = New-Directory -Path (Join-Path $Root '_工作区\硬链接探测')
    $source = Join-Path $probeRoot ("source-$([Guid]::NewGuid().ToString('N')).tmp")
    $link = "$source.link"
    try {
        [System.IO.File]::WriteAllText($source, 'hard-link-probe', [System.Text.UTF8Encoding]::new($false))
        New-Item -ItemType HardLink -Path $link -Target $source | Out-Null
        return $true
    } catch {
        return $false
    } finally {
        if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force }
        if (Test-Path -LiteralPath $source) { Remove-Item -LiteralPath $source -Force }
    }
}

function Add-ExistingRecord {
    param([Parameter(Mandatory)][string]$SourceId)
    $metadata = $script:SourceIdIndex[$SourceId]
    $script:Records.Add([pscustomobject]@{
        来源标识 = $SourceId
        名称 = $metadata.原始名称
        分类 = $metadata.分类
        来源 = $metadata.来源站点
        许可证 = $metadata.许可证
        目录 = $metadata.目录
        内容SHA256 = $metadata.内容SHA256
        状态 = '已验证，复用既有素材'
    })
}

function Move-ValidatedAsset {
    param(
        [Parameter(Mandatory)][string]$StagePath,
        [Parameter(Mandatory)][string]$Category,
        [Parameter(Mandatory)][string]$AssetDirectoryName,
        [Parameter(Mandatory)]$Metadata,
        [Parameter(Mandatory)][string]$SourceId
    )

    $contentHash = Get-DirectoryContentHash -Path $StagePath
    if ($script:ContentHashIndex.ContainsKey($contentHash)) {
        $existing = $script:ContentHashIndex[$contentHash]
        $script:Duplicates.Add([pscustomobject]@{
            来源标识 = $SourceId
            内容SHA256 = $contentHash
            重复于 = $existing
            时间 = (Get-Date).ToUniversalTime().ToString('o')
        })
        Remove-Item -LiteralPath $StagePath -Recurse -Force
        return [pscustomobject]@{ 已导入 = $false; 重复 = $true; 路径 = $existing; 内容SHA256 = $contentHash }
    }

    $categoryRoot = New-Directory -Path (Join-Path $LibraryRoot $Category)
    $destination = Join-Path $categoryRoot $AssetDirectoryName
    $suffix = 2
    while (Test-Path -LiteralPath $destination) {
        $destination = Join-Path $categoryRoot ("{0}_{1}" -f $AssetDirectoryName, $suffix)
        $suffix++
    }
    Move-Item -LiteralPath $StagePath -Destination $destination

    $Metadata | Add-Member -NotePropertyName '内容SHA256' -NotePropertyValue $contentHash
    $Metadata | Add-Member -NotePropertyName '目录' -NotePropertyValue $destination
    $Metadata | Add-Member -NotePropertyName '导入时间' -NotePropertyValue ((Get-Date).ToUniversalTime().ToString('o'))
    Write-JsonFile -Path (Join-Path $destination '来源与许可证信息.json') -Value $Metadata
    $licenseText = @"
来源站点：$($Metadata.来源站点)
来源页面：$($Metadata.来源页面)
许可证：$($Metadata.许可证)
许可证链接：$($Metadata.许可证链接)
商业使用：允许（CC0，无需署名；保留来源记录以便追溯）
获取时间：$($Metadata.导入时间)
内容 SHA-256：$contentHash
"@
    Write-Utf8File -Path (Join-Path $destination '来源与许可证信息.txt') -Content $licenseText
    $script:ContentHashIndex[$contentHash] = $destination
    return [pscustomobject]@{ 已导入 = $true; 重复 = $false; 路径 = $destination; 内容SHA256 = $contentHash }
}

function Save-PendingArchive {
    param(
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][string]$SourceId
    )
    if (-not (Test-Path -LiteralPath $ArchivePath)) { return $null }
    $pendingRoot = New-Directory -Path (Join-Path $LibraryRoot '_待人工复核\压缩包')
    $name = "{0}_{1}" -f ($SourceId -replace '[^A-Za-z0-9._-]', '_'), (Split-Path -Leaf $ArchivePath)
    $destination = Join-Path $pendingRoot $name
    $suffix = 2
    while (Test-Path -LiteralPath $destination) {
        $destination = Join-Path $pendingRoot (([System.IO.Path]::GetFileNameWithoutExtension($name)) + "_$suffix" + [System.IO.Path]::GetExtension($name))
        $suffix++
    }
    Move-Item -LiteralPath $ArchivePath -Destination $destination
    return $destination
}

function Add-Failure {
    param(
        [Parameter(Mandatory)][string]$SourceId,
        [Parameter(Mandatory)][string]$SourcePage,
        [Parameter(Mandatory)][string]$Reason,
        [string]$RetainedPath
    )
    $script:Failures.Add([pscustomobject]@{
        来源标识 = $SourceId
        来源页面 = $SourcePage
        原因 = $Reason
        保留文件 = $RetainedPath
        时间 = (Get-Date).ToUniversalTime().ToString('o')
    })
}

function Install-KenneyAsset {
    param([Parameter(Mandatory)][string]$Slug)
    $sourceId = "kenney:$Slug"
    $sourcePage = "https://kenney.nl/assets/$Slug"
    if ($script:SourceIdIndex.ContainsKey($sourceId)) {
        Add-ExistingRecord -SourceId $sourceId
        return
    }
    $archivePath = Join-Path $script:DownloadRoot ("kenney_{0}_{1}.zip" -f $Slug, $script:RunId)
    $stagePath = Join-Path $script:StageRoot ("kenney_{0}_{1}" -f $Slug, [Guid]::NewGuid().ToString('N'))
    try {
        $page = Get-WebText -Url $sourcePage
        if ($page -notmatch 'Creative Commons CC0') {
            throw '来源页面未明确声明 Creative Commons CC0，已拒绝下载。'
        }
        $downloadMatch = [regex]::Match($page, "id='donate-text' href='([^']+\.zip)'")
        if (-not $downloadMatch.Success) { throw '未找到官方 ZIP 下载链接。' }
        $titleMatch = [regex]::Match($page, '<h1[^>]*>([^<]+)</h1>')
        $title = if ($titleMatch.Success) { [System.Net.WebUtility]::HtmlDecode($titleMatch.Groups[1].Value).Trim() } else { $Slug }
        $fileCountMatch = [regex]::Match($page, '(?s)>Files</td>\s*<td>(\d+)×</td>')
        $fileCount = if ($fileCountMatch.Success) { [int]$fileCountMatch.Groups[1].Value } else { $null }
        $downloadUrl = [System.Net.WebUtility]::HtmlDecode($downloadMatch.Groups[1].Value)
        $category = Get-KenneyCategory -Slug $Slug

        Download-File -Url $downloadUrl -Destination $archivePath
        $archiveHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
        Expand-VerifiedZip -ZipPath $archivePath -Destination $stagePath
        $validation = Test-AssetCompleteness -Path $stagePath
        if ($validation.结果 -ne '通过') {
            $pending = Save-PendingArchive -ArchivePath $archivePath -SourceId $sourceId
            $reviewDirectory = New-Directory -Path (Join-Path $LibraryRoot ("_待人工复核\\{0}" -f ($sourceId -replace ':', '_')))
            Move-Item -LiteralPath $stagePath -Destination (Join-Path $reviewDirectory '解压内容')
            Add-Failure -SourceId $sourceId -SourcePage $sourcePage -Reason ("模型完整性校验失败：" + ($validation.问题 -join '；')) -RetainedPath $pending
            return
        }

        $metadata = [pscustomobject]@{
            来源站点 = 'Kenney'
            来源页面 = $sourcePage
            下载地址 = $downloadUrl
            原始名称 = $title
            来源标识 = $sourceId
            分类 = $category
            许可证 = 'Creative Commons CC0 1.0 Universal'
            许可证链接 = 'https://creativecommons.org/publicdomain/zero/1.0/'
            许可证证据 = '官方素材页面的 License 字段明确标注 Creative Commons CC0。'
            官方页面标注文件数 = $fileCount
            压缩包SHA256 = $archiveHash
            验证 = $validation
        }
        $result = Move-ValidatedAsset -StagePath $stagePath -Category $category -AssetDirectoryName ("Kenney_{0}" -f $Slug) -Metadata $metadata -SourceId $sourceId
        Remove-Item -LiteralPath $archivePath -Force
        $script:Records.Add([pscustomobject]@{
            来源标识 = $sourceId; 名称 = $title; 分类 = $category; 来源 = 'Kenney'; 许可证 = 'CC0 1.0'; 目录 = $result.路径; 内容SHA256 = $result.内容SHA256; 状态 = if ($result.重复) { '内容重复，未重复保存' } else { '已导入并验证' }
        })
    } catch {
        $pending = Save-PendingArchive -ArchivePath $archivePath -SourceId $sourceId
        if (Test-Path -LiteralPath $stagePath) { Remove-Item -LiteralPath $stagePath -Recurse -Force }
        Add-Failure -SourceId $sourceId -SourcePage $sourcePage -Reason $_.Exception.Message -RetainedPath $pending
        Write-Warning "Kenney 素材失败：$Slug；$($_.Exception.Message)"
    }
}

function Install-PolyHavenAsset {
    param([Parameter(Mandatory)][string]$AssetId)
    $sourceId = "polyhaven:$AssetId"
    $sourcePage = "https://polyhaven.com/a/$AssetId"
    if ($script:SourceIdIndex.ContainsKey($sourceId)) {
        Add-ExistingRecord -SourceId $sourceId
        return
    }
    $stagePath = Join-Path $script:StageRoot ("polyhaven_{0}_{1}" -f $AssetId, [Guid]::NewGuid().ToString('N'))
    try {
        $info = (Get-WebText -Url "https://api.polyhaven.com/info/$AssetId") | ConvertFrom-Json
        $files = (Get-WebText -Url "https://api.polyhaven.com/files/$AssetId") | ConvertFrom-Json
        if ($null -eq $files.gltf -or $null -eq $files.gltf.'1k' -or $null -eq $files.gltf.'1k'.gltf) {
            throw '官方 API 未提供 1k glTF 主文件，跳过以保证配套素材完整性。'
        }
        $spec = $files.gltf.'1k'.gltf
        New-Directory -Path $stagePath | Out-Null
        $downloadItems = New-Object System.Collections.Generic.List[object]
        $downloadItems.Add([pscustomobject]@{ 相对路径 = (Split-Path -Leaf $spec.url); URL = $spec.url; MD5 = $spec.md5; 类型 = '主模型' })
        foreach ($property in $spec.include.PSObject.Properties) {
            $downloadItems.Add([pscustomobject]@{ 相对路径 = $property.Name; URL = $property.Value.url; MD5 = $property.Value.md5; 类型 = '配套素材' })
        }
        foreach ($item in $downloadItems) {
            $localPath = Get-SafeChildPath -Root $stagePath -RelativePath $item.相对路径
            Download-File -Url $item.URL -Destination $localPath
            $actualMd5 = (Get-FileHash -LiteralPath $localPath -Algorithm MD5).Hash.ToLowerInvariant()
            if ($actualMd5 -ne ([string]$item.MD5).ToLowerInvariant()) {
                throw "MD5 校验失败：$($item.相对路径)"
            }
        }
        $validation = Test-AssetCompleteness -Path $stagePath
        if ($validation.结果 -ne '通过') {
            $reviewDirectory = New-Directory -Path (Join-Path $LibraryRoot ("_待人工复核\\{0}" -f ($sourceId -replace ':', '_')))
            Move-Item -LiteralPath $stagePath -Destination (Join-Path $reviewDirectory '下载内容')
            Add-Failure -SourceId $sourceId -SourcePage $sourcePage -Reason ("模型完整性校验失败：" + ($validation.问题 -join '；'))
            return
        }
        $category = Get-PolyHavenCategory -Name $AssetId -Info $info
        $metadata = [pscustomobject]@{
            来源站点 = 'Poly Haven'
            来源页面 = $sourcePage
            官方API = "https://api.polyhaven.com/files/$AssetId"
            原始名称 = $info.name
            作者 = $info.authors
            官方文件树SHA1 = $info.files_hash
            来源标识 = $sourceId
            分类 = $category
            许可证 = 'Creative Commons CC0 1.0 Universal'
            许可证链接 = 'https://polyhaven.com/license'
            许可证证据 = 'Poly Haven 官方许可页声明其全部 HDRI、纹理和 3D 模型采用 CC0。'
            下载文件 = $downloadItems.ToArray()
            验证 = $validation
        }
        $result = Move-ValidatedAsset -StagePath $stagePath -Category $category -AssetDirectoryName ("PolyHaven_{0}_1k_glTF" -f $AssetId) -Metadata $metadata -SourceId $sourceId
        $script:Records.Add([pscustomobject]@{
            来源标识 = $sourceId; 名称 = $info.name; 分类 = $category; 来源 = 'Poly Haven'; 许可证 = 'CC0 1.0'; 目录 = $result.路径; 内容SHA256 = $result.内容SHA256; 状态 = if ($result.重复) { '内容重复，未重复保存' } else { '已导入并验证' }
        })
    } catch {
        if (Test-Path -LiteralPath $stagePath) { Remove-Item -LiteralPath $stagePath -Recurse -Force }
        $failureReason = $_.Exception.Message
        if ($_.ScriptStackTrace) { $failureReason += "`n$($_.ScriptStackTrace)" }
        Add-Failure -SourceId $sourceId -SourcePage $sourcePage -Reason $failureReason
        Write-Warning "Poly Haven 素材失败：$AssetId；$failureReason"
    }
}

function Optimize-ContentDeduplication {
    param([Parameter(Mandatory)][string]$Root)
    $hashes = @{}
    $hardlinks = New-Object System.Collections.Generic.List[object]
    if (-not $script:HardLinkSupported) {
        return $hardlinks.ToArray()
    }
    $assetRoots = Get-ChildItem -LiteralPath $Root -Directory | Where-Object { $_.Name -notmatch '^_' }
    foreach ($category in $assetRoots) {
        $contentFiles = @(Get-ChildItem -LiteralPath $category.FullName -File -Recurse | Where-Object {
            $script:ContentExtensions -contains $_.Extension.ToLowerInvariant() -and $_.Length -gt 0
        })
        foreach ($file in $contentFiles) {
            $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            if (-not $hashes.ContainsKey($hash)) {
                $hashes[$hash] = $file.FullName
                continue
            }
            $canonical = $hashes[$hash]
            if ($canonical -eq $file.FullName) { continue }
            try {
                $temporaryLink = "$($file.FullName).hardlink-$([Guid]::NewGuid().ToString('N'))"
                New-Item -ItemType HardLink -Path $temporaryLink -Target $canonical | Out-Null
                Remove-Item -LiteralPath $file.FullName -Force
                Move-Item -LiteralPath $temporaryLink -Destination $file.FullName
                $hardlinks.Add([pscustomobject]@{ SHA256 = $hash; 文件 = $file.FullName; 指向 = $canonical })
            } catch {
                if ((Test-Path -LiteralPath $temporaryLink) -and -not (Test-Path -LiteralPath $file.FullName)) {
                    Move-Item -LiteralPath $temporaryLink -Destination $file.FullName
                }
                Write-Warning "无法对重复文件建立硬链接：$($file.FullName)；$($_.Exception.Message)"
            }
        }
    }
    return $hardlinks.ToArray()
}

function Remove-VerifiedArchives {
    $pendingRoot = Join-Path $LibraryRoot '_待人工复核\压缩包'
    if (-not (Test-Path -LiteralPath $pendingRoot)) { return }
    $verifiedHashes = @{}
    $metadataFiles = @(Get-ChildItem -LiteralPath $LibraryRoot -Filter '来源与许可证信息.json' -Recurse -File -ErrorAction SilentlyContinue)
    foreach ($metadataFile in $metadataFiles) {
        try {
            $metadata = Get-Content -LiteralPath $metadataFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($metadata.压缩包SHA256 -and $metadata.验证.结果 -eq '通过') {
                $verifiedHashes[[string]$metadata.压缩包SHA256] = $metadataFile.FullName
            }
        } catch {
            Write-Warning "忽略无法读取的压缩包校验元数据：$($metadataFile.FullName)"
        }
    }
    $archives = @(Get-ChildItem -LiteralPath $pendingRoot -File -Filter '*.zip' -ErrorAction SilentlyContinue)
    foreach ($archive in $archives) {
        $archiveHash = (Get-FileHash -LiteralPath $archive.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        if (-not $verifiedHashes.ContainsKey($archiveHash)) { continue }
        $archivePath = $archive.FullName
        $metadataPath = $verifiedHashes[$archiveHash]
        Remove-Item -LiteralPath $archivePath -Force
        $script:DeletedArchives.Add([pscustomobject]@{
            压缩包 = $archivePath
            SHA256 = $archiveHash
            验证元数据 = $metadataPath
            删除时间 = (Get-Date).ToUniversalTime().ToString('o')
        })
    }
}

function Initialize-Library {
    $null = New-Directory -Path $LibraryRoot
    $script:DownloadRoot = New-Directory -Path (Join-Path $LibraryRoot '_工作区\下载缓存')
    $script:StageRoot = New-Directory -Path (Join-Path $LibraryRoot '_工作区\解压与验证')
    $script:MetadataRoot = New-Directory -Path (Join-Path $LibraryRoot '_元数据')
    $script:ReportRoot = New-Directory -Path (Join-Path $LibraryRoot '_报告')
    $null = New-Directory -Path (Join-Path $LibraryRoot '_待人工复核')
    Get-ExistingContentHashIndex -Root $LibraryRoot
    $script:HardLinkSupported = Test-HardLinkSupport -Root $LibraryRoot

    try {
        $cc0Text = Get-WebText -Url 'https://creativecommons.org/publicdomain/zero/1.0/legalcode.txt'
    } catch {
        $cc0Text = "CC0 1.0 Universal 官方文本：`r`nhttps://creativecommons.org/publicdomain/zero/1.0/legalcode.txt`r`n`r`n下载此文本时发生错误：$($_.Exception.Message)"
    }
    Write-Utf8File -Path (Join-Path $script:MetadataRoot '许可证\CC0-1.0-官方文本.txt') -Content $cc0Text

    $readme = @"
# Movy 动画 3D 素材库

本目录只导入来源页明确标为可商用的素材；当前批次仅接受 CC0 1.0 授权。

- 每个素材包均含 `来源与许可证信息.json` 与 `来源与许可证信息.txt`。
- ZIP 文件先通过路径穿越、条目数、解压体积与压缩比检查，再进行解压。
- 仅当结构与配套素材校验通过时，才会删除对应 ZIP 压缩包。
- 内容包使用 SHA-256 清单哈希去重；若目标文件系统支持 NTFS 硬链接，跨包重复的模型和纹理会以硬链接去重并保留相对路径。
- `_待人工复核` 内的素材没有通过自动完整性校验，保留原文件与原因，不会被当作已验证素材。

请在使用前按各包内记录再次确认项目场景和第三方引擎的许可要求。
"@
    Write-Utf8File -Path (Join-Path $LibraryRoot 'README.md') -Content $readme
}

function Get-KenneySlugs {
    $all = New-Object System.Collections.Generic.List[string]
    1..4 | ForEach-Object {
        $url = if ($_ -eq 1) { 'https://kenney.nl/assets/category:3D' } else { "https://kenney.nl/assets/category:3D/page:$_" }
        $html = Get-WebText -Url $url
        [regex]::Matches($html, 'https://kenney\.nl/assets/([a-z0-9-]+)') | ForEach-Object {
            $slug = $_.Groups[1].Value
            if ($slug -notmatch '^(category|series|tag)$') { $all.Add($slug) }
        }
    }
    return @($all | Sort-Object -Unique)
}

function Invoke-Collection {
    Initialize-Library
    $script:SearchLog.Add([pscustomobject]@{
        来源 = 'Kenney'; 范围 = '官方 3D 分类前 4 页'; 许可筛选 = '来源页必须明确显示 Creative Commons CC0'; 结果 = '仅导入通过筛选、完整性校验的素材包'
    })
    $script:SearchLog.Add([pscustomobject]@{
        来源 = 'Poly Haven'; 范围 = '官方 3D Models API'; 许可筛选 = '官方许可页声明全站模型为 CC0；仅选 1k glTF 与 API 声明的配套文件'; 结果 = '仅导入 MD5 与完整性校验均通过的模型'
    })
    $script:SearchLog.Add([pscustomobject]@{
        来源 = 'Quaternius / Sketchfab / CGTrader / Blend Swap'; 范围 = '公开 3D 素材站'; 许可筛选 = '未将站点级声明视为单个素材许可'; 结果 = '本批次未自动导入，避免混入需逐项核验或带附加限制的素材'
    })

    if (-not $SkipKenney) {
        $slugs = @(Get-KenneySlugs | Select-Object -First $KenneyLimit)
        Write-Host "开始处理 Kenney CC0 3D 素材：$(@($slugs).Count) 项"
        foreach ($slug in $slugs) { Install-KenneyAsset -Slug $slug }
    }

    if (-not $SkipPolyHaven) {
        $polyHavenAssets = @(@(
            'adjustable_wrench', 'flathead_screwdriver', 'wooden_hammer_01', 'measuring_tape_01', 'Camera_01',
            'classic_laptop', 'circuit_board', 'gamepad', 'security_camera_01', 'alarm_clock_01', 'lightbulb_01',
            'magnifying_glass_01', 'binoculars', 'industrial_microscope', 'medical_box', 'korean_fire_extinguisher_01',
            'standing_chalkboard_01', 'stationery_supplies', 'WetFloorSign_01', 'utility_box_01', 'office_notepads',
            'painted_wooden_chair_01', 'wooden_table_02', 'wooden_crate_01', 'barrel_03', 'food_apple_01', 'lemon',
            'wooden_bowl_02', 'potted_plant_04', 'moon_rock_02', 'Television_01', 'modular_industrial_pipes_01',
            'covered_car', 'fire_alarm'
        ) | Select-Object -First $PolyHavenLimit)
        Write-Host "开始处理 Poly Haven CC0 3D 模型：$(@($polyHavenAssets).Count) 项"
        foreach ($asset in $polyHavenAssets) { Install-PolyHavenAsset -AssetId $asset }
    }

    $hardlinks = Optimize-ContentDeduplication -Root $LibraryRoot
    Remove-VerifiedArchives
    $runFinishedAt = (Get-Date).ToUniversalTime().ToString('o')
    $manifest = [pscustomobject]@{
        生成时间 = $runFinishedAt
        开始时间 = $script:RunStartedAt
        已导入或去重项 = $script:Records.ToArray()
        失败或待复核项 = $script:Failures.ToArray()
        内容包去重记录 = $script:Duplicates.ToArray()
        文件硬链接去重记录 = @($hardlinks)
        已删除验证压缩包 = $script:DeletedArchives.ToArray()
        文件级去重说明 = if ($script:HardLinkSupported) { '目标文件系统支持硬链接；已对跨包重复的模型与贴图进行硬链接去重。' } else { '目标文件系统不支持硬链接；为避免破坏模型相对路径，仅执行整包内容 SHA-256 去重。' }
        检索与许可筛选记录 = $script:SearchLog.ToArray()
    }
    Write-JsonFile -Path (Join-Path $script:MetadataRoot '素材清单.json') -Value $manifest -Depth 14
    Write-JsonFile -Path (Join-Path $script:ReportRoot '验证与去重报告.json') -Value $manifest -Depth 14
    $script:Records.ToArray() | Select-Object 来源标识, 名称, 分类, 来源, 许可证, 目录, 内容SHA256, 状态 | Export-Csv -LiteralPath (Join-Path $script:MetadataRoot '素材索引.csv') -NoTypeInformation -Encoding UTF8
    $summary = @"
采集完成：$runFinishedAt
已导入/去重：$($script:Records.Count)
待复核/失败：$($script:Failures.Count)
内容包去重：$($script:Duplicates.Count)
文件硬链接去重：$(@($hardlinks).Count)
详细记录：$($script:ReportRoot)\验证与去重报告.json
"@
    Write-Utf8File -Path (Join-Path $script:ReportRoot '本次采集摘要.txt') -Content $summary
    Write-Host $summary
}

Invoke-Collection
