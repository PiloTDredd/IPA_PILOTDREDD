# Компоненты и их обновление.
#   Первая установка (Setup): весь набор из релиза IPA Downloader (UpdateRepo, kda2495) — ipatool и инструменты iPhone.
#   Обновление ipatool (Tool): напрямую из релизов ipatool-cpp (ToolRepo, Sorvigolova), архив <платформа>_ipatool-cpp.zip.
#     Так исправления входа доходят без ожидания новой сборки IPA Downloader (ноябрь 2026, kda2495/IPA_Downloader#29).
# Версии: MainApp/ipatool-cpp-version.txt — версия ipatool-cpp; MainApp/ipatool-version.txt — версия набора IPA Downloader.
# Установка: архив релиза → проверка SHA-256 из GitHub API → проверка запуска → резервная копия в MainApp_previous → замена.
# Релиз IPA PILOTDREDD бинарники не содержит (в ipatool-cpp вшиты библиотеки Apple, ideviceinstaller — GPL).

function Test-DreddNeedsSetup {
    # Компонентов нет совсем: ни ipatool в MainApp/настройках/папках 4.x.
    param([Parameter(Mandatory)]$Context)
    return -not $Context.Binaries.Ipatool
}

$script:ToolVersionFile = 'ipatool-version.txt'
$script:CppVersionFile = 'ipatool-cpp-version.txt'

function Get-DreddMainAppDir {
    # Папка MainApp рядом с программой — только её программа обновляет сама (чужие папки 4.2/настроек не трогаются).
    param([Parameter(Mandatory)]$Context)
    return Join-Path $Context.AppRoot 'MainApp'
}

function Read-DreddVersionFile([string]$Path) {
    $t = Read-DreddTextFile -Path $Path
    if ($t -and $t.Trim() -match '^\d+(\.\d+){1,3}$') { return $t.Trim() }
    return $null
}

function Get-DreddToolVersion {
    # Версия ipatool-cpp в MainApp или $null, если неизвестна (ipatool пришёл из набора IPA Downloader — версия не записана).
    param([Parameter(Mandatory)]$Context)
    return Read-DreddVersionFile (Join-Path (Get-DreddMainAppDir $Context) $script:CppVersionFile)
}

function Get-DreddBundleVersion {
    # Версия набора IPA Downloader, из которого поставлены компоненты, или $null.
    param([Parameter(Mandatory)]$Context)
    return Read-DreddVersionFile (Join-Path (Get-DreddMainAppDir $Context) $script:ToolVersionFile)
}

function Get-DreddToolAssetPattern {
    # Архив ipatool-cpp для платформы: windows_amd64_ipatool-cpp.zip, macOS_arm64_ipatool-cpp.zip…
    # С 1.3.3 в имени есть версия: windows_amd64_ipatool-cpp-1.3.4.zip (в 1.3.3 лежали оба варианта).
    # С 1.3.5 — версия впереди, платформа через дефис: ipatool-cpp-1.3.5-windows-amd64.zip (как exe внутри).
    param([Parameter(Mandatory)]$Context)
    $plat = [string]$Context.Platform.BinaryFolder
    if (-not $plat) { return '^$' }
    $old = [regex]::Escape($plat) + '_ipatool-cpp(-\d+(\.\d+)+)?\.zip'
    $new = 'ipatool-cpp-\d+(\.\d+)+-' + [regex]::Escape(($plat -replace '_', '-')) + '\.zip'
    return '^(' + $old + '|' + $new + ')$'
}

function Get-DreddToolFileName {
    # Имя ipatool в MainApp без версии: ipatool-cpp-1.3.4-windows-amd64.exe → ipatool-cpp-windows-amd64.exe.
    # Убирается любой фрагмент версии, начинающийся с цифры (1.3.4b-, 1.3.5-rc1-), если за ним идёт платформа.
    # Так новый файл заменяет старый, а не ложится рядом (ADR-028).
    param([Parameter(Mandatory)][string]$Name)
    return ($Name -replace '(?i)^ipatool-cpp-\d.*?-(?=(windows|macos|linux)[-_.])', 'ipatool-cpp-')
}

$script:IpatoolStagingName = '~ipatool.new'   # не попадает под маску ipatool*: программа никогда не выберет недописанный файл

function Get-DreddBackupSlot {
    <#
      Путь для резервной копии <BackupDir>\<Name>. Если там уже лежит старая копия, она не перезаписывается:
      переименовывается в <Name>.<yyyyMMdd-HHmmss> (время её изменения; при совпадении — с суффиксом -2, -3…).
    #>
    param([Parameter(Mandatory)][string]$BackupDir, [Parameter(Mandatory)][string]$Name)
    [void][System.IO.Directory]::CreateDirectory($BackupDir)
    $slot = Join-Path $BackupDir $Name
    if ([System.IO.File]::Exists($slot)) {
        $stamp = [System.IO.File]::GetLastWriteTime($slot).ToString('yyyyMMdd-HHmmss')
        $keep = "$slot.$stamp"
        for ($n = 2; [System.IO.File]::Exists($keep); $n++) { $keep = "$slot.$stamp-$n" }
        [System.IO.File]::Move($slot, $keep)
    }
    return $slot
}

function Install-DreddIpatoolBinary {
    <#
      Единственный путь сохранения ipatool в папку платформы — и при первой установке, и при обновлениях (ADR-028).
      Порядок выбран так, чтобы в любой момент (даже если процесс убьют) в папке был рабочий ipatool:
        1) новый файл копируется во временный ~ipatool.new (под маску ipatool* не попадает);
        2) каноническое имя подменяется атомарно: File.Replace (старый файл уходит в резервную копию) или File.Move;
        3) остальные ipatool* (имена с версией) переносятся в резервную копию. Не получилось — файл остаётся,
           это не ошибка: выбирается каноническое имя (Select-DreddIpatoolFile).
      Резервные копии не перезаписываются (Get-DreddBackupSlot). Шаги 1–2 пишутся в $Journal для отката.
    #>
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$PlatformDir,
        [Parameter(Mandatory)][string]$BackupDir,
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.Generic.List[object]]$Journal,
        $Reporter
    )
    $dest = Join-Path $PlatformDir (Get-DreddToolFileName ([System.IO.Path]::GetFileName($SourcePath)))
    $staging = Join-Path $PlatformDir $script:IpatoolStagingName
    # Остаток прерванной установки — удаляем, он никогда не был рабочим файлом.
    if ([System.IO.File]::Exists($staging)) { [System.IO.File]::Delete($staging) }
    [System.IO.File]::Copy($SourcePath, $staging, $false)
    $Journal.Add(@{ Kind = 'New'; Dest = $staging })
    if ([System.IO.File]::Exists($dest)) {
        $slot = Get-DreddBackupSlot -BackupDir $BackupDir -Name ([System.IO.Path]::GetFileName($dest))
        [System.IO.File]::Replace($staging, $dest, $slot)
        $Journal.Add(@{ Kind = 'Replaced'; Dest = $dest; Backup = $slot })
    } else {
        [System.IO.File]::Move($staging, $dest)
        $Journal.Add(@{ Kind = 'New'; Dest = $dest })
    }
    foreach ($f in @([System.IO.Directory]::GetFiles($PlatformDir, 'ipatool*'))) {
        if ([string]::Equals($f, $dest, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        try {
            [System.IO.File]::Move($f, (Get-DreddBackupSlot -BackupDir $BackupDir -Name ([System.IO.Path]::GetFileName($f))))
        } catch {
            Write-DreddReport -Reporter $Reporter -Type log -Level Warning -Area 'Update' -Message ("{0}: {1}" -f [System.IO.Path]::GetFileName($f), $_.Exception.Message)
        }
    }
    return $dest
}

function Undo-DreddIpatoolInstall {
    # Откат по журналу в обратном порядке: новые файлы удаляются, подменённый файл возвращается из резервной копии.
    param([System.Collections.Generic.List[object]]$Journal)
    if (-not $Journal) { return }
    for ($i = $Journal.Count - 1; $i -ge 0; $i--) {
        $e = $Journal[$i]
        try {
            if ($e.Kind -eq 'New') { if ([System.IO.File]::Exists($e.Dest)) { [System.IO.File]::Delete($e.Dest) } }
            elseif ($e.Kind -eq 'Replaced') {
                if ([System.IO.File]::Exists($e.Backup)) { [System.IO.File]::Replace($e.Backup, $e.Dest, $null) }
            }
        } catch { }
    }
}

function Get-DreddLatestRelease {
    # Последний релиз: Tag, Version, Url, Kind, Asset { Name, Url, Size, Sha256 } (архив релиза).
    # Kind = Bundle — набор IPA Downloader (UpdateRepo); Tool — ipatool-cpp для этой платформы (ToolRepo).
    param([Parameter(Mandatory)]$Context, [scriptblock]$Fetch, [ValidateSet('Bundle', 'Tool')][string]$Kind = 'Bundle')
    if (-not $Fetch) { $Fetch = { param($url) Invoke-DreddWebText -Url $url -TimeoutSec 20 -Retries 2 } }
    $setting = if ($Kind -eq 'Tool') { 'ToolRepo' } else { 'UpdateRepo' }
    $repo = [string]$Context.Settings[$setting]
    if ($repo -notmatch '^[\w.-]+/[\w.-]+$') { throw "Invalid $setting" }
    $pattern = if ($Kind -eq 'Tool') { Get-DreddToolAssetPattern $Context } else { '\.zip$' }
    $json = (& $Fetch "https://api.github.com/repos/$repo/releases/latest") | ConvertFrom-Json
    $tag = [string](Get-DreddProp $json 'tag_name')
    $asset = $null
    foreach ($a in @(Get-DreddProp $json 'assets' @())) {
        $name = [string](Get-DreddProp $a 'name')
        if ($name -notmatch $pattern) { continue }
        $digest = [string](Get-DreddProp $a 'digest' '')
        $asset = [pscustomobject]@{
            Name = $name; Url = [string](Get-DreddProp $a 'browser_download_url'); Size = [long](Get-DreddProp $a 'size' 0)
            Sha256 = $(if ($digest -match '^sha256:([0-9a-fA-F]{64})$') { $Matches[1].ToLowerInvariant() } else { $null })
        }
        break
    }
    [pscustomobject]@{ Tag = $tag; Version = [regex]::Match($tag, '\d+(\.\d+)+').Value; Url = "https://github.com/$repo/releases"; Kind = $Kind; Asset = $asset }
}

function Test-DreddAppUpdate {
    <#
      Новая версия самой IPA PILOTDREDD (релизы AppRepo на GitHub). Результат: Ok, Current, Latest, IsNewer, Url, Notes, Error.
      Только уведомление: файлы программы не заменяются (пользователь копирует новую папку поверх старой).
      Url — всегда страница релиза на github.com (чужой адрес из ответа не открывается).
    #>
    param([Parameter(Mandatory)]$Context, [scriptblock]$Fetch)
    if (-not $Fetch) { $Fetch = { param($url) Invoke-DreddWebText -Url $url -TimeoutSec 20 -Retries 2 } }
    $res = [ordered]@{ Ok = $false; Current = $script:DreddVersion; Latest = $null; IsNewer = $false; Url = $null; Notes = ''; Error = $null }
    $repo = [string]$Context.Settings['AppRepo']
    if ($repo -notmatch '^[\w.-]+/[\w.-]+$') { $res.Error = 'Invalid AppRepo'; return [pscustomobject]$res }
    try {
        $json = (& $Fetch "https://api.github.com/repos/$repo/releases/latest") | ConvertFrom-Json
        $tag = [string](Get-DreddProp $json 'tag_name')
        $ver = [regex]::Match($tag, '\d+\.\d+\.\d+').Value
        $res.Ok = $true
        $res.Latest = $ver
        $res.Url = "https://github.com/$repo/releases/latest"
        $html = [string](Get-DreddProp $json 'html_url' '')
        if ($html -match "^https://github\.com/$([regex]::Escape($repo))/releases/") { $res.Url = $html }
        # Заметки к релизу: без markdown-заголовков и пустых строк, не длиннее 500 символов.
        $body = [string](Get-DreddProp $json 'body' '')
        $lines = @($body -split "`r?`n" | ForEach-Object { ($_ -replace '^\s*#+\s*', '' -replace '\*\*', '').TrimEnd() } | Where-Object { $_.Trim() })
        $notes = $lines -join "`n"
        if ($notes.Length -gt 500) { $notes = $notes.Substring(0, 500).TrimEnd() + '…' }
        $res.Notes = $notes
        if ($ver) { $res.IsNewer = (Compare-DreddVersion $script:DreddVersion $ver) -eq -1 }
    } catch { $res.Error = (Get-DreddWebErrorText $_.Exception) }
    return [pscustomobject]$res
}

function Test-DreddToolUpdate {
    <#
      Тихая проверка: Ok, Current, Latest, IsNewer, CanInstall, Reason, Release, NeedsSetup.
      CanInstall — можно обновить автоматически (MainApp рядом с программой или компонентов нет вовсе, у архива есть SHA-256).
      NeedsSetup — первый запуск: компонентов нет, ставится набор IPA Downloader (с инструментами устройств).
      Иначе сравнивается версия ipatool-cpp с его последним релизом; если версия не записана (ipatool из набора
      IPA Downloader) — обновление предлагается один раз, после него версия известна.
    #>
    param([Parameter(Mandatory)]$Context, [scriptblock]$Fetch)
    $setup = Test-DreddNeedsSetup $Context
    $current = if ($setup) { $null } else { Get-DreddToolVersion $Context }
    $res = [ordered]@{ Ok = $false; Current = $current; Latest = $null; IsNewer = $false; CanInstall = $false; Reason = $null; Release = $null; Error = $null; NeedsSetup = $setup }
    try { $rel = Get-DreddLatestRelease -Context $Context -Fetch $Fetch -Kind $(if ($setup) { 'Bundle' } else { 'Tool' }) }
    catch { $res.Error = (Get-DreddWebErrorText $_.Exception); return [pscustomobject]$res }
    $res.Ok = $true; $res.Release = $rel; $res.Latest = $rel.Version
    if ($setup -or -not $current) { $res.IsNewer = [bool]$rel.Version }
    elseif ($rel.Version) { $res.IsNewer = (Compare-DreddVersion $current $rel.Version) -eq -1 }
    if (-not $res.IsNewer) { return [pscustomobject]$res }
    if (-not $setup -and $Context.Binaries.RootSource -ne 'app') { $res.Reason = 'NotOwnFolder' }
    elseif (-not $rel.Asset) { $res.Reason = 'NoAsset' }
    elseif (-not $rel.Asset.Sha256) { $res.Reason = 'NoChecksum' }
    else { $res.CanInstall = $true }
    return [pscustomobject]$res
}

function Save-DreddWebFile {
    # Загрузка с повтором при временных сбоях GitHub (502/503/504, обрыв, таймаут): до $Retries повторов через 2, 5, 10 с.
    param([string]$Url, [string]$Path, [long]$ExpectedSize, $Reporter, $CancellationToken, [int]$Retries = 3)
    for ($attempt = 0; ; $attempt++) {
        try { Save-DreddWebFileOnce -Url $Url -Path $Path -ExpectedSize $ExpectedSize -Reporter $Reporter -CancellationToken $CancellationToken; return }
        catch [System.OperationCanceledException] { throw }
        catch {
            if ($attempt -ge $Retries -or -not (Test-DreddTransientWebError $_.Exception)) { throw }
            Write-DreddReport -Reporter $Reporter -Type log -Level Warning -Area 'Update' -Message ("retry {0}/{1}: {2}" -f ($attempt + 1), $Retries, (Get-DreddWebErrorText $_.Exception))
            Wait-DreddRetryDelay -Attempt $attempt -CancellationToken $CancellationToken
        }
    }
}

function Save-DreddWebFileOnce {
    # Загрузка файла с прогрессом (сообщения progress { Percent; Bytes }) и отменой.
    param([string]$Url, [string]$Path, [long]$ExpectedSize, $Reporter, $CancellationToken)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.UserAgent = "IPA-PilotDredd/$script:DreddVersion"
    $req.Timeout = 30000; $req.ReadWriteTimeout = 60000
    $resp = $req.GetResponse()
    try {
        $total = if ($resp.ContentLength -gt 0) { $resp.ContentLength } else { $ExpectedSize }
        $in = $resp.GetResponseStream()
        $out = [System.IO.File]::Create($Path)
        try {
            $buf = New-Object byte[] 262144
            $done = 0L; $lastPct = -1
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                if ($null -ne $CancellationToken -and $CancellationToken.IsCancellationRequested) { throw (New-Object System.OperationCanceledException) }
                $out.Write($buf, 0, $n); $done += $n
                $pct = if ($total -gt 0) { [int]($done * 100 / $total) } else { $null }
                if ($pct -ne $lastPct) { $lastPct = $pct; Write-DreddReport -Reporter $Reporter -Type progress -Area 'Update' -Value @{ Percent = $pct; Bytes = $done } }
            }
        } finally { $out.Dispose(); $in.Dispose() }
    } finally { $resp.Dispose() }
}

function Install-DreddToolUpdate {
    <#
      Ставит ipatool из архива релиза. Результат: Ok, Version, ErrorKey, Message.
      Файлы заменяются только после проверки хеша и пробного запуска; при сбое замены всё возвращается из резервной копии.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Release, $Reporter, $CancellationToken, [string]$ZipPath)
    $fail = { param($k, $m) [pscustomobject]@{ Ok = $false; Version = $null; ErrorKey = $k; Message = $m } }
    # -Setup: первая установка — вся папка платформы (ipatool + инструменты устройств и их DLL).
    $setup = Test-DreddNeedsSetup $Context
    if (-not $setup -and $Context.Binaries.RootSource -ne 'app') { return (& $fail 'Err.UpdateNotOwnFolder' '') }
    $asset = $Release.Asset
    if (-not $asset -or -not $asset.Sha256) { return (& $fail 'Err.UpdateNoChecksum' '') }
    $mainApp = Get-DreddMainAppDir $Context
    $work = Join-Path $Context.TempRoot ('update_' + [guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($work)
    try {
        $zip = $ZipPath
        if (-not $zip) {
            $zip = Join-Path $work 'release.zip'
            Write-DreddReport -Reporter $Reporter -Type status -Area 'Update' -Message 'download'
            try { Save-DreddWebFile -Url $asset.Url -Path $zip -ExpectedSize $asset.Size -Reporter $Reporter -CancellationToken $CancellationToken }
            catch [System.OperationCanceledException] { return (& $fail 'Err.Cancelled' '') }
            catch { return (& $fail $(if (Test-DreddTransientWebError $_.Exception) { 'Err.GitHubBusy' } else { 'Err.Network' }) (Get-DreddWebErrorText $_.Exception)) }
        }
        Write-DreddReport -Reporter $Reporter -Type status -Area 'Update' -Message 'verify'
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $asset.Sha256) { return (& $fail 'Err.UpdateChecksum' "$hash ≠ $($asset.Sha256)") }

        $x = Join-Path $work 'x'
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $x)
        $platDir = $Context.Platform.BinaryFolder
        $new = @{}
        if ($Release.Kind -eq 'Tool') {
            # Релиз ipatool-cpp: архив для одной платформы, внутри один файл ipatool-cpp-<платформа>[.exe].
            $found = @([System.IO.Directory]::GetFiles($x, 'ipatool-cpp-*', [System.IO.SearchOption]::AllDirectories))
            if ($found.Count -eq 1) { $new[$platDir] = $found[0] }
        } else {
            # Набор IPA Downloader: …/MainApp/<платформа>/ipatool-cpp-*
            foreach ($f in [System.IO.Directory]::GetFiles($x, 'ipatool-cpp-*', [System.IO.SearchOption]::AllDirectories)) {
                $plat = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($f))
                $parent = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($f)))
                if ($parent -eq 'MainApp') { $new[$plat] = $f }
            }
        }
        if (-not $new.ContainsKey($platDir)) { return (& $fail 'Err.UpdateBadArchive' "no ipatool for $platDir") }

        # Пробный запуск нового ipatool для текущей платформы (без аргументов печатает справку).
        $probe = Invoke-DreddProcess -FilePath $new[$platDir] -TimeoutSec 20 -CancellationToken $CancellationToken
        if ($probe.Output -notmatch 'ipatool') { return (& $fail 'Err.UpdateBadArchive' 'new ipatool does not start') }

        Write-DreddReport -Reporter $Reporter -Type status -Area 'Update' -Message 'install'
        $backupRoot = Join-Path $Context.AppRoot 'MainApp_previous'
        $journal = New-Object System.Collections.Generic.List[object]
        try {
            foreach ($plat in $new.Keys) {
                $destDir = Join-Path $mainApp $plat
                if ($setup -and $plat -eq $platDir) {
                    # Первая установка: копируем папку платформы из релиза (файлы, которых ещё нет), кроме ipatool —
                    # он идёт тем же путём, что и обновления (каноническое имя, ADR-028).
                    [void][System.IO.Directory]::CreateDirectory($destDir)
                    foreach ($f in [System.IO.Directory]::GetFiles([System.IO.Path]::GetDirectoryName($new[$plat]))) {
                        $fn = [System.IO.Path]::GetFileName($f)
                        if ($fn -like 'ipatool*') { continue }
                        $to = Join-Path $destDir $fn
                        if (-not [System.IO.File]::Exists($to)) { [System.IO.File]::Copy($f, $to); $journal.Add(@{ Kind = 'New'; Dest = $to }) }
                    }
                } elseif (-not [System.IO.Directory]::Exists($destDir)) {
                    if ($plat -eq $platDir) { throw "MainApp\$plat not found" }
                    continue
                }
                [void](Install-DreddIpatoolBinary -SourcePath $new[$plat] -PlatformDir $destDir -BackupDir (Join-Path $backupRoot $plat) -Journal $journal -Reporter $Reporter)
            }
        } catch {
            Undo-DreddIpatoolInstall -Journal $journal
            return (& $fail 'Err.UpdateInstall' $_.Exception.Message)
        }
        $file = if ($Release.Kind -eq 'Tool') { $script:CppVersionFile } else { $script:ToolVersionFile }
        $prev = Read-DreddVersionFile (Join-Path $mainApp $file)
        if ($prev) { Write-DreddTextFile -Path (Get-DreddBackupSlot -BackupDir $backupRoot -Name $file) -Content $prev }
        Write-DreddTextFile -Path (Join-Path $mainApp $file) -Content $Release.Version
        $label = if ($Release.Kind -eq 'Tool') { 'ipatool-cpp' } else { 'IPA Downloader' }
        Write-DreddReport -Reporter $Reporter -Type log -Level Success -Area 'Update' -Message ("{0} {1} → {2}" -f $label, $(if ($prev) { $prev } else { '?' }), $Release.Version)
        return [pscustomobject]@{ Ok = $true; Version = $Release.Version; ErrorKey = $null; Message = '' }
    } finally {
        try { if ([System.IO.Directory]::Exists($work)) { [System.IO.Directory]::Delete($work, $true) } } catch { }
    }
}
