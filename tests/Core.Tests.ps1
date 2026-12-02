# Тесты ядра IPADredd.Core. Без сети и без реального ~/.ipatool: всё в изолированной временной папке.

Import-Module (Join-Path $appRoot 'src/Core/IPADredd.Core.psm1') -Force -DisableNameChecking

$TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('IPADreddTests_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][System.IO.Directory]::CreateDirectory($TestRoot)
$fixtures = Join-Path $here 'fixtures'

function New-TestContext {
    $root = Join-Path $TestRoot ('app_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    [void][System.IO.Directory]::CreateDirectory((Join-Path $root 'Files'))
    $list = @('Telegram: 686449807', 'YouTube: 544007664', 'Банк [тест]: 1111111111', 'Дубль: 686449807', 'Сбербанк Онлайн: 492224193', 'Шереметьево: 1068124428', 'App6: 100006', 'App7: 100007', 'App8: 100008', 'App9: 100009', 'App10: 100010') -join "`n"
    [System.IO.File]::WriteAllText((Join-Path $root 'Files/AppsList.txt'), $list, (New-Object System.Text.UTF8Encoding($false)))
    $home1 = Join-Path $root '.ipatool'
    [void][System.IO.Directory]::CreateDirectory($home1)
    $ctx = New-DreddContext -AppRoot $root -IpatoolHome $home1 -TempRoot (Join-Path $root 'tmp')
    $ctx.Binaries = [pscustomobject]@{ Root = $fixtures; RootSource = 'test'; Ipatool = (Join-Path $fixtures 'fake-ipatool.cmd'); IdeviceInstaller = $null; IdeviceId = $null; IdeviceInfo = $null; MissingDlls = @(); Candidates = @(); Notes = @() }
    $state = Join-Path $root 'state'
    [void][System.IO.Directory]::CreateDirectory($state)
    $env:FAKE_STATE_DIR = $state
    $env:FAKE_IPATOOL_HOME = $home1
    $env:FAKE_SLOW = $null
    return $ctx
}

# ---------------- Код и кодировка ----------------

Test 'All scripts parse without errors' {
    $bad = @()
    foreach ($f in Get-ChildItem -LiteralPath $appRoot -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1' }) {
        $t = $null; $e = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$t, [ref]$e)
        if ($e.Count) { $bad += "$($f.Name): $($e[0].Message)" }
    }
    Assert-Equal 0 $bad.Count ($bad -join '; ')
}

Test 'All scripts are UTF-8 with BOM (required by Windows PowerShell 5.1)' {
    $noBom = @(Get-ChildItem -LiteralPath $appRoot -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1' } | Where-Object {
        $b = [System.IO.File]::ReadAllBytes($_.FullName); -not ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
    } | ForEach-Object { $_.Name })
    Assert-Equal 0 $noBom.Count ("Without BOM: " + ($noBom -join ', '))
}

Test 'XAML files are well-formed XML' {
    foreach ($f in Get-ChildItem -LiteralPath (Join-Path $appRoot 'src/GUI') -Recurse -Filter '*.xaml') {
        $x = New-Object System.Xml.XmlDocument
        $x.LoadXml([System.IO.File]::ReadAllText($f.FullName))
    }
}

Test 'Module exports the public API' {
    $cmds = @(Get-Command -Module IPADredd.Core)
    Assert-True ($cmds.Count -ge 80) "Only $($cmds.Count) commands exported"
    foreach ($n in 'Invoke-DreddDownload', 'Connect-DreddAppleId', 'Get-DreddDevices', 'Get-DreddIpaMetadata', 'Protect-LogText', 'Get-DreddProp') {
        Assert-True ([bool](Get-Command $n -ErrorAction SilentlyContinue)) "$n missing"
    }
}

# ---------------- Маскирование ----------------

Test 'Protect-LogText masks emails, passwords, passphrase, auth code and cookies' {
    $t = Protect-LogText 'ipatool auth login -e john.doe@mail.ru -p S3cr3t!pass -a 123456 --keychain-passphrase abcdef0123'
    Assert-NotMatch $t 'S3cr3t' 'password leaked.'
    Assert-NotMatch $t '123456' 'auth code leaked.'
    Assert-NotMatch $t 'abcdef0123' 'passphrase leaked.'
    Assert-NotMatch $t 'john\.doe' 'email local part leaked.'
    Assert-Match $t 'j\*\*\*@mail\.ru' 'email should be masked as j***@mail.ru.'
    $c = Protect-LogText "Cookie: session=abc123; mz_at0=xyz`nSet-Cookie: x=y`npassword=hunter2&token=tok42"
    Assert-NotMatch $c 'abc123|xyz|hunter2|tok42' 'cookie/token leaked.'
    $s = Protect-LogText 'value TopSecretValue here' -SecretValues @('TopSecretValue')
    Assert-NotMatch $s 'TopSecretValue' 'explicit secret leaked.'
    Assert-Equal "plain text" (Protect-LogText ("$([char]27)[32mplain text$([char]27)[0m")) 'ANSI codes not removed.'
}

# ---------------- Настройки и списки ----------------

Test 'Settings keep unknown 4.2 keys and normalize values' {
    $ctx = New-TestContext
    [System.IO.File]::WriteAllText($ctx.SettingsPath, "Language=EN`r`nMode=Downloader`r`nKeychainEnabled=False`r`nTheme=Purple`r`n")
    $s = Get-DreddSettings -Path $ctx.SettingsPath
    Assert-Equal 'EN' $s['Language']
    Assert-Equal 'Dark' $s['Theme'] 'invalid theme must fall back to Dark.'
    Set-DreddSetting -Path $ctx.SettingsPath -Key 'Theme' -Value 'Light' -Settings $s
    $raw = [System.IO.File]::ReadAllText($ctx.SettingsPath)
    Assert-Match $raw 'Mode=Downloader' 'unknown key lost.'
    Assert-Match $raw 'Theme=Light'
    Assert-Equal 'Light' $s['Theme']
}

Test 'Apps lists: parsing, duplicates, search with special characters, ID queries' {
    $ctx = New-TestContext
    $pop = @(Get-DreddPopularApps -Context $ctx)
    Assert-Equal 11 $pop.Count
    Assert-Equal 10 @(Remove-DreddDuplicateIds -Items $pop).Count 'duplicate ID not removed.'
    Assert-Equal 1 @(Search-DreddLocalApps -Context $ctx -Query '[тест]').Count 'literal [ ] search failed.'
    Assert-Equal 0 @(Search-DreddLocalApps -Context $ctx -Query '*?[').Count
    Assert-Equal 1 @(Search-DreddLocalApps -Context $ctx -Query 'сбер').Count 'case-insensitive Cyrillic search failed.'
    Assert-Equal @('686449807', '544007664') (Split-DreddIdQuery '686449807, 544007664')
    Assert-Equal $null (Split-DreddIdQuery '12345, abc')
    Assert-Equal $null (Split-DreddIdQuery '12345')
}

Test 'Custom list overrides names and rejects duplicates' {
    $ctx = New-TestContext
    Assert-True (Add-DreddCustomApp -Context $ctx -Name 'Мой Телеграм' -AppId '686449807')
    Assert-False (Add-DreddCustomApp -Context $ctx -Name 'Again' -AppId '686449807') 'duplicate accepted.'
    Assert-Equal 'Мой Телеграм' (Resolve-DreddAppName -Context $ctx -AppId '686449807')
    $found = @(Search-DreddLocalApps -Context $ctx -Query 'тел')
    Assert-Equal 'Custom' $found[0].Source
}

# ---------------- Истории ----------------

Test 'PurchasedAppsList: reads 4.1 object format, always writes arrays' {
    $ctx = New-TestContext
    $legacy = '{ "a@example.com": { "name": "Шереметьево", "appid": "1068124428" }, "b@example.com": [ { "name": "X", "appid": "1" } ] }'
    [System.IO.File]::WriteAllText($ctx.PurchasedPath, $legacy)
    Assert-Equal 1 @(Get-DreddPurchasedApps -Context $ctx -Account 'a@example.com').Count
    Assert-Equal 2 @(Get-DreddPurchasedApps -Context $ctx).Count
    [void](Add-DreddPurchasedApp -Context $ctx -Account 'c@example.com' -AppId '686449807' -Name 'Telegram')
    $raw = [System.IO.File]::ReadAllText($ctx.PurchasedPath)
    Assert-Match $raw '"c@example\.com":\s*\[' 'single element must be an array.'
    Assert-Match $raw '"a@example\.com":\s*\[' 'legacy object must become an array.'
    $parsed = $raw | ConvertFrom-Json
    Assert-Equal 'Telegram' @($parsed.'c@example.com')[0].Name
    Assert-False (Add-DreddPurchasedApp -Context $ctx -Account 'c@example.com' -AppId '686449807' -Name 'Telegram') 'duplicate added.'
}

Test 'Download history masks account email' {
    $ctx = New-TestContext
    Add-DreddHistoryEntry -Context $ctx -Kind Download -AppId '1' -Name 'One' -Version '1.0' -Account 'secret.person@example.com' -File 'One.ipa'
    Add-DreddHistoryEntry -Context $ctx -Kind Install -Name 'One' -Target 'iPhone' -Result Error -Message 'fail'
    $h = @(Get-DreddDownloadHistory -Context $ctx)
    Assert-Equal 2 $h.Count
    Assert-NotMatch ([System.IO.File]::ReadAllText($ctx.HistoryPath)) 'secret\.person' 'email stored in history.'
}

# ---------------- plist и IPA ----------------

function New-BinaryPlist {
    # Минимальный bplist00: словарь из ASCII-ключей и строк (ASCII или UTF-16).
    param([System.Collections.Specialized.OrderedDictionary]$Dict)
    $objects = New-Object System.Collections.Generic.List[byte[]]
    $encStr = {
        param([string]$s)
        $ascii = -not ($s.ToCharArray() | Where-Object { [int]$_ -gt 127 })
        if ($ascii) { $bytes = [System.Text.Encoding]::ASCII.GetBytes($s); $type = 0x50 } else { $bytes = [System.Text.Encoding]::BigEndianUnicode.GetBytes($s); $type = 0x60 }
        $len = $s.Length
        $hdr = if ($len -lt 15) { [byte[]]@($type -bor $len) } else { [byte[]]@(($type -bor 0x0F), 0x10, $len) }
        , ([byte[]](@($hdr) + @($bytes)))
    }
    $n = $Dict.Count
    $objects.Add($null)
    foreach ($k in $Dict.Keys) { $objects.Add((& $encStr $k)) }
    foreach ($k in $Dict.Keys) { $objects.Add((& $encStr ([string]$Dict[$k]))) }
    $refs = [byte[]](1..(2 * $n))
    $objects[0] = [byte[]](@([byte](0xD0 -bor $n)) + $refs)
    $ms = New-Object System.IO.MemoryStream
    $hdr = [System.Text.Encoding]::ASCII.GetBytes('bplist00'); $ms.Write($hdr, 0, 8)
    $offsets = @()
    foreach ($o in $objects) { $offsets += [int]$ms.Position; $ms.Write($o, 0, $o.Length) }
    $tableOffset = [int]$ms.Position
    foreach ($off in $offsets) { $ms.WriteByte([byte]$off) }
    $trailer = New-Object byte[] 32
    $trailer[6] = 1; $trailer[7] = 1; $trailer[15] = [byte]$objects.Count; $trailer[23] = 0; $trailer[31] = [byte]$tableOffset
    $ms.Write($trailer, 0, 32)
    return , $ms.ToArray()
}

Test 'PlistReader parses XML and binary plists' {
    $xml = [System.Text.Encoding]::UTF8.GetBytes('<?xml version="1.0"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>A</key><string>Привет</string><key>N</key><integer>42</integer><key>B</key><true/><key>L</key><array><string>x</string></array></dict></plist>')
    $d = [IPADredd.PlistReader]::Parse($xml)
    Assert-Equal 'Привет' $d['A']
    Assert-Equal 42 $d['N']
    Assert-Equal $true $d['B']
    $o = New-Object System.Collections.Specialized.OrderedDictionary
    $o['CFBundleIdentifier'] = 'com.test.app'; $o['MinimumOSVersion'] = '14.0'; $o['CFBundleDisplayName'] = 'Тест'
    $bin = New-BinaryPlist $o
    $bd = [IPADredd.PlistReader]::Parse($bin)
    Assert-Equal 'com.test.app' $bd['CFBundleIdentifier']
    Assert-Equal '14.0' $bd['MinimumOSVersion']
    Assert-Equal 'Тест' $bd['CFBundleDisplayName'] 'UTF-16 string failed.'
}

function New-TestIpa {
    param([string]$Path, [byte[]]$InfoPlist)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $fs = [System.IO.File]::Open($Path, 'Create')
    $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
    $e = $zip.CreateEntry('Payload/Test.app/Info.plist'); $s = $e.Open(); $s.Write($InfoPlist, 0, $InfoPlist.Length); $s.Dispose()
    $e2 = $zip.CreateEntry('iTunesMetadata.plist'); $w = New-Object System.IO.StreamWriter($e2.Open())
    $w.Write('<?xml version="1.0"?><plist version="1.0"><dict><key>itemId</key><integer>777777</integer><key>appleId</key><string>buyer@example.com</string></dict></plist>'); $w.Dispose()
    $zip.Dispose(); $fs.Dispose()
}

Test 'IPA metadata from binary Info.plist (bug A1 of 4.2) without reading the buyer Apple ID' {
    $o = New-Object System.Collections.Specialized.OrderedDictionary
    $o['CFBundleName'] = 'BinApp'; $o['CFBundleIdentifier'] = 'com.bin.app'; $o['CFBundleShortVersionString'] = '3.2.1'; $o['MinimumOSVersion'] = '16.4'
    $ipa = Join-Path $TestRoot 'bin.ipa'
    New-TestIpa -Path $ipa -InfoPlist (New-BinaryPlist $o)
    $m = Get-DreddIpaMetadata -Path $ipa
    Assert-Equal $null $m.Error
    Assert-Equal 'BinApp' $m.Name
    Assert-Equal '3.2.1' $m.Version
    Assert-Equal '16.4' $m.MinIOS
    Assert-Equal '777777' $m.AppStoreId
    Assert-NotMatch (($m | Out-String)) 'buyer@example' 'buyer Apple ID must not be read.'
    $broken = Join-Path $TestRoot 'broken.ipa'
    [System.IO.File]::WriteAllText($broken, 'not a zip')
    Assert-True ([bool](Get-DreddIpaMetadata -Path $broken).Error) 'broken IPA must report an error.'
}

function New-ZipWithEntries {
    param([string]$Path, [hashtable]$Entries)
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $fs = [System.IO.File]::Open($Path, 'Create')
    $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)
    foreach ($k in $Entries.Keys) {
        $bytes = $Entries[$k]
        if ($bytes -is [string]) { $bytes = [System.Text.Encoding]::UTF8.GetBytes($bytes) }
        $s = $zip.CreateEntry($k).Open(); $s.Write($bytes, 0, $bytes.Length); $s.Dispose()
    }
    $zip.Dispose(); $fs.Dispose()
}

function New-MachO64 {
    # Минимальный Mach-O 64 с одной командой LC_ENCRYPTION_INFO_64 (0x2C) и заданным cryptid.
    param([int]$CryptId)
    $b = New-Object byte[] 64
    [BitConverter]::GetBytes([Convert]::ToUInt32('FEEDFACF', 16)).CopyTo($b, 0)
    [BitConverter]::GetBytes([uint32]1).CopyTo($b, 16)      # ncmds
    [BitConverter]::GetBytes([uint32]24).CopyTo($b, 20)     # sizeofcmds
    [BitConverter]::GetBytes([uint32]0x2C).CopyTo($b, 32)   # cmd
    [BitConverter]::GetBytes([uint32]24).CopyTo($b, 36)     # cmdsize
    [BitConverter]::GetBytes([uint32]$CryptId).CopyTo($b, 48)
    return , $b
}

Test 'Signature: Ad Hoc profile, UDID and expiry checks; decrypted Mach-O; App Store build' {
    $info = '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleName</key><string>Sig</string><key>CFBundleExecutable</key><string>Sig</string><key>CFBundleShortVersionString</key><string>1.0</string></dict></plist>'
    $exp = (Get-Date).AddDays(30).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $prov = "<?xml version=`"1.0`"?><plist version=`"1.0`"><dict><key>Name</key><string>Test Profile</string><key>TeamName</key><string>Test Team</string><key>ExpirationDate</key><date>$exp</date><key>ProvisionedDevices</key><array><string>00008130-AAAA</string></array><key>Entitlements</key><dict><key>get-task-allow</key><false/></dict></dict></plist>"
    $provBytes = [byte[]](@([byte]0x30, [byte]0x82, [byte]0x01) + [System.Text.Encoding]::UTF8.GetBytes($prov) + @([byte]0xA0, [byte]0x00))
    $adhoc = Join-Path $TestRoot 'adhoc.ipa'
    New-ZipWithEntries -Path $adhoc -Entries @{ 'Payload/Sig.app/Info.plist' = $info; 'Payload/Sig.app/embedded.mobileprovision' = $provBytes; 'Payload/Sig.app/Sig' = (New-MachO64 0) }
    $m = Get-DreddIpaMetadata -Path $adhoc
    Assert-Equal 'AdHoc' $m.SignType
    Assert-Equal 'Test Team' $m.SignTeam
    Assert-Equal $null (Test-DreddSignatureForDevice -SignType $m.SignType -SignExpires $m.SignExpires -SignDevices $m.SignDevices -Udid '00008130-aaaa') 'UDID in profile must pass (case-insensitive).'
    Assert-Equal 'Sign.Problem.NoDevice' (Test-DreddSignatureForDevice -SignType $m.SignType -SignExpires $m.SignExpires -SignDevices $m.SignDevices -Udid '00008130-BBBB').Key
    Assert-Equal 'Sign.Problem.Expired' (Test-DreddSignatureForDevice -SignType 'AdHoc' -SignExpires (Get-Date).AddDays(-1) -SignDevices @('X') -Udid 'X').Key

    $dec = Join-Path $TestRoot 'decrypted.ipa'
    New-ZipWithEntries -Path $dec -Entries @{ 'Payload/Sig.app/Info.plist' = $info; 'Payload/Sig.app/Sig' = (New-MachO64 0); 'Payload/Sig.app/SC_Info/Sig.sinf' = 'x' }
    $d = Get-DreddIpaMetadata -Path $dec
    Assert-Equal 'Decrypted' $d.SignType 'decrypted binary (cryptid=0) must not be treated as App Store even with SC_Info.'
    Assert-True (Test-DreddSignatureForDevice -SignType $d.SignType -Udid 'X').Blocking

    $store = Join-Path $TestRoot 'store.ipa'
    New-ZipWithEntries -Path $store -Entries @{ 'Payload/Sig.app/Info.plist' = $info; 'Payload/Sig.app/Sig' = (New-MachO64 1) }
    $s = Get-DreddIpaMetadata -Path $store
    Assert-Equal 'AppStore' $s.SignType
    Assert-True $s.Encrypted
    Assert-False (Test-DreddSignatureForDevice -SignType 'AppStore' -Udid 'X').Blocking
}

Test 'Import-DreddIpaToLibrary copies without overwriting and keeps the original' {
    $src = Join-Path $TestRoot 'import_src'; $lib = Join-Path $TestRoot 'import_lib'
    [void][System.IO.Directory]::CreateDirectory($src)
    $f = Join-Path $src 'My App.ipa'; [System.IO.File]::WriteAllText($f, 'ipa')
    $a = Import-DreddIpaToLibrary -Path $f -Folder $lib
    $b = Import-DreddIpaToLibrary -Path $f -Folder $lib
    Assert-Equal 'My App.ipa' ([System.IO.Path]::GetFileName($a))
    Assert-Equal 'My App_2.ipa' ([System.IO.Path]::GetFileName($b))
    Assert-True ([System.IO.File]::Exists($f)) 'original must remain.'
    Assert-Equal $a (Import-DreddIpaToLibrary -Path $a -Folder $lib) 'a file already in the library must not be copied again.'
}

Test 'File names: template, invalid characters, no overwrite' {
    Assert-Equal 'My_App_1.0_iOS_15.0+.ipa' (Get-DreddIpaFileName -Name 'My: App?' -Version '1.0' -MinIOS '15.0')
    Assert-Equal 'App_unknown_iOS_NA+.ipa' (Get-DreddIpaFileName -Name '' -Version '' -MinIOS '')
    Assert-Equal 'X_1_iOS_12+_user@example.com.ipa' (Get-DreddIpaFileName -Name 'X' -Version '1' -MinIOS '12' -Account 'user@example.com')
    $dir = Join-Path $TestRoot 'names'; [void][System.IO.Directory]::CreateDirectory($dir)
    [System.IO.File]::WriteAllText((Join-Path $dir 'a.ipa'), 'x')
    Assert-Equal (Join-Path $dir 'a_2.ipa') (Get-DreddUniquePath -Folder $dir -FileName 'a.ipa')
}

Test 'iOS version comparison' {
    Assert-True (Test-DreddIosCompatible -MinIOS '15.0' -DeviceVersion '17.2.1')
    Assert-False (Test-DreddIosCompatible -MinIOS '16.4' -DeviceVersion '16.3')
    Assert-True (Test-DreddIosCompatible -MinIOS '15' -DeviceVersion '15.0')
    Assert-Equal $null (Test-DreddIosCompatible -MinIOS 'NA' -DeviceVersion '17.0')
}

# ---------------- Процессы ----------------

Test 'Argument quoting follows Windows rules' {
    Assert-Equal 'a "b c" "x\"y" "C:\dir with space\\"' (ConvertTo-DreddArgumentString @('a', 'b c', 'x"y', 'C:\dir with space\'))
    Assert-Equal '""' (ConvertTo-DreddArgumentString @(''))
}

Test 'Invoke-DreddProcess captures output, exit code and masks the command line' {
    $r = Invoke-DreddProcess -FilePath 'cmd.exe' -ArgumentList @('/c', 'echo hello & echo oops 1>&2 & exit 3') -SecretValues @('hello')
    Assert-Equal 3 $r.ExitCode
    Assert-Match $r.StdOut 'hello'
    Assert-Match $r.StdErr 'oops'
    Assert-NotMatch $r.CommandLine 'hello' 'secret visible in command line.'
}

Test 'Invoke-DreddProcess timeout and cancellation kill the process tree' {
    $r = Invoke-DreddProcess -FilePath 'cmd.exe' -ArgumentList @('/c', 'ping -n 30 127.0.0.1 >nul') -TimeoutSec 1
    Assert-True $r.TimedOut 'timeout not detected.'
    Assert-True ($r.Duration.TotalSeconds -lt 8) "timeout took $($r.Duration.TotalSeconds) s."
    $cts = New-Object System.Threading.CancellationTokenSource
    $cts.CancelAfter(700)
    $r2 = Invoke-DreddProcess -FilePath 'cmd.exe' -ArgumentList @('/c', 'ping -n 30 127.0.0.1 >nul') -CancellationToken $cts.Token
    Assert-True $r2.Cancelled 'cancel not detected.'
    Assert-True ($r2.Duration.TotalSeconds -lt 8) "cancel took $($r2.Duration.TotalSeconds) s."
}

# ---------------- Бинарники ----------------

Test 'Find-DreddBinaries prefers settings, then app MainApp, then 4.2, then 4.1' {
    $base = Join-Path $TestRoot ('bins_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $app = Join-Path $base 'IPA_Dredd_4.3.0'
    $v42 = Join-Path $base 'IPA_Downloader_4.2.0/MainApp/windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($app); [void][System.IO.Directory]::CreateDirectory($v42)
    foreach ($f in 'ipatool-cpp-windows-amd64.exe', 'idevice_id.exe', 'ideviceinstaller.exe', 'ideviceinfo.exe') { [System.IO.File]::WriteAllText((Join-Path $v42 $f), '') }
    $b = Find-DreddBinaries -AppRoot $app
    Assert-Equal 'v4.2' $b.RootSource
    Assert-True ([bool]$b.IdeviceId)
    # Набор DLL зависит от сборки инструментов — его проверяет пробный запуск в диагностике, а не список файлов.
    Assert-Equal 0 @($b.MissingDlls).Count 'a fixed DLL list must not be reported as missing.'
    $own = Join-Path $app 'MainApp/windows_amd64'; [void][System.IO.Directory]::CreateDirectory($own)
    [System.IO.File]::WriteAllText((Join-Path $own 'ipatool-cpp-windows-amd64.exe'), '')
    $b2 = Find-DreddBinaries -AppRoot $app
    Assert-Equal 'app' $b2.RootSource
    Assert-True ($b2.IdeviceId -like '*IPA_Downloader_4.2.0*') 'device tools should fall back to 4.2 folder.'
    $b3 = Find-DreddBinaries -AppRoot $app -Configured (Join-Path $base 'IPA_Downloader_4.2.0/MainApp')
    Assert-Equal 'settings' $b3.RootSource
}

# ---------------- Аккаунты ----------------

Test 'Accounts: park, restore, forget (4.2 layout), path traversal rejected' {
    $ctx = New-TestContext
    $h = $ctx.IpatoolHome
    foreach ($f in 'account', 'cookies', 'login') { [System.IO.File]::WriteAllText((Join-Path $h $f), "A-$f") }
    [System.IO.File]::WriteAllText((Join-Path $h 'keychain-passphrase'), 'KP')
    Save-DreddActiveAccount -Context $ctx -Email 'a@example.com'
    Assert-False ([System.IO.File]::Exists((Join-Path $h 'account'))) 'active file not moved.'
    Assert-Equal 'A-account' ([System.IO.File]::ReadAllText((Join-Path $h 'a@example.com/account')))
    Assert-Equal 1 @(Get-DreddSavedAccounts -Context $ctx).Count
    [void](Restore-DreddSavedAccount -Context $ctx -Email 'a@example.com')
    Assert-True ([System.IO.File]::Exists((Join-Path $h 'cookies')))
    Assert-False ([System.IO.Directory]::Exists((Join-Path $h 'a@example.com'))) 'empty account folder not removed.'
    Clear-DreddActiveAccount -Context $ctx
    Assert-True ([System.IO.File]::Exists((Join-Path $h 'keychain-passphrase'))) 'keychain-passphrase must never be deleted.'
    Assert-False (Test-DreddAccountName '..\evil')
    Assert-False (Test-DreddAccountName 'a/b')
    $threw = $false; try { Remove-DreddSavedAccount -Context $ctx -Email '..' } catch { $threw = $true }
    Assert-True $threw 'path traversal accepted.'
}

# ---------------- ipatool (фейк) ----------------

Test 'Auth info: no session and active session' {
    $ctx = New-TestContext
    $r = Get-DreddAuthInfo -Context $ctx
    Assert-False $r.Success
    [System.IO.File]::WriteAllText((Join-Path $ctx.IpatoolHome 'account'), 'x')
    New-Item -ItemType File -Path (Join-Path $env:FAKE_STATE_DIR 'logged_in') | Out-Null
    $log = New-Object System.Collections.Generic.List[object]
    $r2 = Get-DreddAuthInfo -Context $ctx -Reporter $log
    Assert-True $r2.Success
    Assert-Equal 'user@example.com' $r2.Email
    Assert-Equal 'US' $r2.Storefront
    Assert-NotMatch (($log | ForEach-Object { $_.Message }) -join "`n") 'Test User' 'account owner name written to the log.'
}

Test 'Login: 2FA request, wrong password, success creates login marker; password never logged' {
    $ctx = New-TestContext
    $log = New-Object System.Collections.Generic.List[object]
    $r = Connect-DreddAppleId -Context $ctx -Email 'user@example.com' -Password 'need2fa' -Reporter $log
    Assert-False $r.Success
    Assert-True $r.NeedsCode '2FA not detected.'
    $r2 = Connect-DreddAppleId -Context $ctx -Email 'user@example.com' -Password 'wrong' -Reporter $log
    Assert-Equal 'Err.BadCredentials' $r2.ErrorKey
    $sec = New-Object System.Security.SecureString; foreach ($c in 'goodPassw0rd'.ToCharArray()) { $sec.AppendChar($c) }
    $r3 = Connect-DreddAppleId -Context $ctx -Email 'user@example.com' -Password $sec -Reporter $log
    Assert-True $r3.Success "login failed: $($r3.ErrorKey) $($r3.Message)"
    Assert-True (Test-DreddLoginMarker -Context $ctx) 'login marker (4.2 compatibility) not created.'
    $all = ($log | ForEach-Object { $_.Message }) -join "`n"
    Assert-NotMatch $all 'goodPassw0rd|need2fa|wrong ' 'password leaked into reporter messages.'
    $calls = [System.IO.File]::ReadAllText((Join-Path $env:FAKE_STATE_DIR 'calls.log'))
    Assert-Match $calls 'kbsync --refresh' 'kbsync not called after login.'
}

Test 'Login with ParkCurrentAs restores the previous session on failure' {
    $ctx = New-TestContext
    [System.IO.File]::WriteAllText((Join-Path $ctx.IpatoolHome 'account'), 'OLD')
    [System.IO.File]::WriteAllText((Join-Path $ctx.IpatoolHome 'login'), '')
    $r = Connect-DreddAppleId -Context $ctx -Email 'new@example.com' -Password 'wrong' -ParkCurrentAs 'old@example.com'
    Assert-False $r.Success
    Assert-Equal 'OLD' ([System.IO.File]::ReadAllText((Join-Path $ctx.IpatoolHome 'account'))) 'previous session not restored.'
}

Test 'Search, versions (newest first), metadata, purchases (iOS only, newest first)' {
    $ctx = New-TestContext
    $s = Search-DreddApps -Context $ctx -Query 'Telegram' -IncludeAppStore
    Assert-True $s.Ok
    $tg = @($s.Apps | Where-Object { $_.ID -eq '686449807' })
    Assert-Equal 1 $tg.Count 'local and App Store results not merged by ID.'
    Assert-Equal '12.0' $tg[0].Version 'App Store version not merged into the local result.'
    $v = Get-DreddAppVersions -Context $ctx -AppId '686449807'
    Assert-Equal @('300', '200', '100') $v.VersionIds
    $m = Get-DreddVersionMetadata -Context $ctx -AppId '686449807' -VersionId '200'
    Assert-Equal '1.0.200' $m.DisplayVersion
    Assert-Equal '2024-01-02' $m.ReleaseDate
    $p = Get-DreddAccountPurchases -Context $ctx
    Assert-True $p.Ok
    Assert-Equal @('2222222', '1111111') @($p.Apps | ForEach-Object { $_.ID })
}

Test 'Purchase writes PurchasedAppsList only on success (fix A6)' {
    $ctx = New-TestContext
    $bad = Invoke-DreddPurchase -Context $ctx -AppId '999' -AppName 'Paid' -Account 'user@example.com'
    Assert-False $bad.Ok
    Assert-False ([System.IO.File]::Exists($ctx.PurchasedPath)) 'failed purchase recorded.'
    $ok = Invoke-DreddPurchase -Context $ctx -AppId '686449807' -AppName 'Telegram' -Account 'user@example.com'
    Assert-True $ok.Ok
    Assert-Equal 1 @(Get-DreddPurchasedApps -Context $ctx -Account 'user@example.com').Count
}

Test 'Download: temp folder, rename, no overwrite, history, progress' {
    $ctx = New-TestContext
    $msgs = New-Object System.Collections.Generic.List[object]
    $r = Invoke-DreddDownload -Context $ctx -AppId '1234567' -AppName 'Fake App' -Account 'user@example.com' -Reporter $msgs
    Assert-True $r.Ok "download failed: $($r.Error.Key) $($r.Error.Message)"
    Assert-Equal 'Fake_App_2.5.1_iOS_15.0+.ipa' ([System.IO.Path]::GetFileName($r.Path))
    Assert-Equal '15.0' $r.Metadata.MinIOS
    $r2 = Invoke-DreddDownload -Context $ctx -AppId '1234567' -AppName 'Fake App' -Account 'user@example.com'
    Assert-Equal 'Fake_App_2.5.1_iOS_15.0+_2.ipa' ([System.IO.Path]::GetFileName($r2.Path)) 'existing file overwritten.'
    Assert-Equal 0 @([System.IO.Directory]::GetDirectories($ctx.TempRoot)).Count 'temp folder not cleaned.'
    Assert-Equal 2 @(Get-DreddDownloadHistory -Context $ctx).Count
    $pct = @($msgs | Where-Object { $_.Type -eq 'progress' -and $_.Value.Percent -ne $null } | ForEach-Object { $_.Value.Percent })
    Assert-True ($pct -contains 100) 'progress percent not parsed.'
    $calls = [System.IO.File]::ReadAllText((Join-Path $env:FAKE_STATE_DIR 'calls.log'))
    Assert-NotMatch $calls '--purchase' '--purchase must not be added unless requested.'
}

Test 'Download: missing license is explained when auto-purchase is off' {
    $ctx = New-TestContext
    $r = Invoke-DreddDownload -Context $ctx -AppId '999' -AppName 'Paid'
    Assert-False $r.Ok
    Assert-Equal 'Err.LicenseNoPurchase' $r.Error.Key
}

Test 'Download: cancellation stops ipatool and cleans up' {
    $ctx = New-TestContext
    $env:FAKE_SLOW = '1'
    try {
        $cts = New-Object System.Threading.CancellationTokenSource
        $cts.CancelAfter(2500)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $r = Invoke-DreddDownload -Context $ctx -AppId '1234567' -AppName 'Fake App' -CancellationToken $cts.Token
        Assert-True $r.Cancelled 'not cancelled.'
        Assert-True ($sw.Elapsed.TotalSeconds -lt 12) "cancel took $($sw.Elapsed.TotalSeconds) s."
        Assert-Equal 0 @([System.IO.Directory]::GetDirectories($ctx.TempRoot)).Count 'temp folder not cleaned after cancel.'
        Assert-Equal 0 @([System.IO.Directory]::GetFiles($ctx.DownloadDir, '*.ipa')).Count 'file appeared after cancel.'
    } finally { $env:FAKE_SLOW = $null }
}

Test 'Error mapping and progress parsing' {
    Assert-Equal 'Err.AuthCode' (Resolve-DreddToolError 'Error: 2FA code is required').Key
    Assert-Equal 'Err.Network' (Resolve-DreddToolError 'Error: Could not resolve host: apple.com').Key
    Assert-Equal 'Err.License' (Resolve-DreddToolError 'Error: license is required').Key
    Assert-Equal 'Err.Unavailable' (Resolve-DreddToolError 'Purchase error: item is temporarily unavailable').Key
    Assert-Equal 'Err.Unknown' (Resolve-DreddToolError 'Something odd').Key
    Assert-Equal 45.5 (Get-DreddProgressFromLine 'downloading 45.5% (10 MB)')
    Assert-Equal 37 (Get-DreddProgressFromLine 'PROGRESS:37')
    Assert-Equal $null (Get-DreddProgressFromLine 'no progress here')
    Assert-Equal $null (Get-DreddProgressFromLine '250%')
    Assert-Equal $null (Get-DreddProgressFromLine 'PROGRESS:250')
}

Test 'Download progress lines do not flood the log; DSID is masked' {
    $ctx = New-TestContext
    $msgs = New-Object System.Collections.Generic.List[object]
    $r = Invoke-DreddDownload -Context $ctx -AppId '1234567' -AppName 'Fake App' -Reporter $msgs
    Assert-True $r.Ok
    Assert-Equal 0 @($msgs | Where-Object { $_.Type -eq 'log' -and $_.Message -match 'PROGRESS' }).Count 'PROGRESS lines written to the log.'
    $pct = @($msgs | Where-Object { $_.Type -eq 'progress' -and $null -ne $_.Value.Percent } | ForEach-Object { $_.Value.Percent })
    # Сообщения из вывода ipatool — без Bytes (тики по размеру папки и финальные 100% идут с Bytes).
    $fromTool = @($msgs | Where-Object { $_.Type -eq 'progress' -and $null -ne $_.Value.Percent -and $null -eq $_.Value.Bytes } | ForEach-Object { $_.Value.Percent })
    Assert-True ($fromTool.Count -gt 0) 'no progress from tool output.'
    Assert-Equal @($fromTool | Select-Object -Unique).Count $fromTool.Count 'repeated progress values are reported more than once.'
    Assert-NotMatch (Protect-LogText '12:00:32 INF dsid=12345678901 header=00 kbsync=AAAA success=true') '12345678901' 'DSID leaked.'
}

# ---------------- Библиотека покупок ----------------

function New-FakeLookup {
    # Подмена iTunes Lookup: возвращает данные только для перечисленных ID; -Fail — сетевая ошибка.
    param([hashtable]$Apps, [switch]$Fail)
    $script:FakeLookupApps = $Apps; $script:FakeLookupFail = [bool]$Fail; $script:FakeLookupUrls = New-Object System.Collections.Generic.List[string]
    return {
        param($url)
        $script:FakeLookupUrls.Add($url)
        if ($script:FakeLookupFail) { throw 'The remote name could not be resolved' }
        $ids = ([regex]::Match($url, 'id=([\d,]+)').Groups[1].Value -split ',')
        $res = @(foreach ($id in $ids) { if ($script:FakeLookupApps.ContainsKey($id)) { $a = $script:FakeLookupApps[$id]; @{ trackId = [long]$id; trackName = $a.Name; version = $a.Version; bundleId = "com.example.$id"; minimumOsVersion = '15.0'; fileSizeBytes = 1048576; sellerName = 'Example'; artworkUrl100 = "https://is1-ssl.mzstatic.com/image/thumb/x/$id/100x100bb.jpg" } } })
        return (@{ resultCount = $res.Count; results = $res } | ConvertTo-Json -Depth 4 -Compress)
    }
}

Test 'Purchase history: only iOS apps, one record per ID, earliest date' {
    $ctx = New-TestContext
    $p = Get-DreddAccountPurchases -Context $ctx
    Assert-True $p.Ok
    Assert-Equal @('2222222', '1111111') @($p.Apps | ForEach-Object { $_.ID }) 'subscriptions/IAP/Mac apps or duplicates not filtered.'
    Assert-Equal ([datetime]'2023-07-09') ($p.Apps[0].SortDate.Date) 'earliest purchase date not kept.'
}

Test 'Purchase library: scan, App Store lookup, statuses, cache without email' {
    $ctx = New-TestContext
    $fetch = New-FakeLookup @{ '2222222' = @{ Name = 'New App'; Version = '3.0' } }
    $r = Update-DreddPurchaseLibrary -Context $ctx -Email 'User@Example.com' -Storefront 'RU' -Fetch $fetch
    Assert-True $r.Ok
    Assert-True $r.LookupOk
    Assert-Match $script:FakeLookupUrls[0] 'country=ru' 'lookup not done in the account region.'
    $path = Get-DreddPurchaseCachePath -Context $ctx -Email 'user@example.com'
    Assert-True ([System.IO.File]::Exists($path)) 'cache not saved (or key depends on email case).'
    Assert-NotMatch $path 'example' 'email in the cache file name.'
    $lib = Read-DreddPurchaseLibrary -Context $ctx -Email 'user@example.com'
    Assert-Equal 2 $lib.Apps.Count
    $new = $lib.Apps | Where-Object { $_.Id -eq '2222222' }
    $old = $lib.Apps | Where-Object { $_.Id -eq '1111111' }
    Assert-Equal 'Available' (Get-DreddPurchaseStatus $new)
    Assert-Equal 'NotInStore' (Get-DreddPurchaseStatus $old) 'missing in App Store must be NotInStore, not "not purchased".'
    Assert-Equal 'Downloaded' (Get-DreddPurchaseStatus $new -LocalVersion '3.0')
    Assert-Equal 'UpdateAvailable' (Get-DreddPurchaseStatus $new -LocalVersion '2.9.1')
    Assert-Equal '2023-07-09' $new.PurchaseDate
}

Test 'Purchase library: failed lookup gives Unverified; attempt errors survive a rescan' {
    $ctx = New-TestContext
    $r = Update-DreddPurchaseLibrary -Context $ctx -Email 'user@example.com' -Storefront 'US' -Fetch (New-FakeLookup @{} -Fail)
    Assert-True $r.Ok 'scan must succeed even if the lookup fails.'
    Assert-False $r.LookupOk
    foreach ($a in $r.Library.Apps) { Assert-Equal 'Unverified' (Get-DreddPurchaseStatus $a) 'lookup failure must not look like NotInStore.' }
    Assert-True (Set-DreddPurchaseAttempt -Context $ctx -Email 'user@example.com' -AppId '1111111' -ErrorKey 'Err.Unavailable' -Message 'item is temporarily unavailable')
    [void](Update-DreddPurchaseLibrary -Context $ctx -Email 'user@example.com' -Storefront 'US' -Fetch (New-FakeLookup @{ '2222222' = @{ Name = 'New App'; Version = '1.0' } }))
    $lib = Read-DreddPurchaseLibrary -Context $ctx -Email 'user@example.com'
    $old = $lib.Apps | Where-Object { $_.Id -eq '1111111' }
    Assert-Equal 'Failed' (Get-DreddPurchaseStatus $old)
    Assert-Equal 'Err.Unavailable' $old.LastErrorKey
    [void](Set-DreddPurchaseAttempt -Context $ctx -Email 'user@example.com' -AppId '1111111' -ErrorKey '')
    $old = (Read-DreddPurchaseLibrary -Context $ctx -Email 'user@example.com').Apps | Where-Object { $_.Id -eq '1111111' }
    Assert-Equal 'NotInStore' (Get-DreddPurchaseStatus $old) 'successful attempt must clear the error.'
    $u = Update-DreddPurchaseLibrary -Context $ctx -Email 'user@example.com' -Storefront '143469-16,29' -Fetch (New-FakeLookup @{})
    Assert-True $u.Ok
    Assert-Equal 0 $script:FakeLookupUrls.Count 'lookup must not guess a region it does not know.'
}

Test 'History: remove selected entries and clear all, files untouched' {
    $ctx = New-TestContext
    Add-DreddHistoryEntry -Context $ctx -Kind Download -AppId '1' -Name 'One' -Result Success
    Add-DreddHistoryEntry -Context $ctx -Kind Install -AppId '2' -Name 'Two' -Result Error
    Add-DreddHistoryEntry -Context $ctx -Kind Download -AppId '3' -Name 'Three' -Result Success
    $h = @(Get-DreddDownloadHistory -Context $ctx)
    $two = $h | Where-Object { $_.Name -eq 'Two' }
    Assert-Equal 1 (Remove-DreddHistoryEntries -Context $ctx -Keys @(Get-DreddHistoryKey $two))
    Assert-Equal @('One', 'Three') @(Get-DreddDownloadHistory -Context $ctx | ForEach-Object { $_.Name } | Sort-Object)
    Assert-Equal 2 (Remove-DreddHistoryEntries -Context $ctx -All)
    Assert-Equal 0 @(Get-DreddDownloadHistory -Context $ctx).Count
}

function New-FakeToolRelease {
    # Архив релиза как у upstream: <root>/MainApp/windows_amd64/ipatool-cpp-*.cmd (печатает "ipatool").
    param([string]$Dir, [string]$Text = 'ipatool-cpp test build')
    $src = Join-Path $Dir 'src'
    $plat = Join-Path $src 'IPA_Downloader_9.9.9\MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($plat)
    [System.IO.File]::WriteAllText((Join-Path $plat 'ipatool-cpp-windows-amd64.cmd'), "@echo $Text`r`n")
    $zip = Join-Path $Dir 'release.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($src, $zip)
    return $zip
}

Test 'Tool update: ipatool-cpp is checked in its own repo, the platform archive is picked' {
    $ctx = New-TestContext
    $ctx.Binaries.RootSource = 'app'
    $plat = $ctx.Platform.BinaryFolder
    [void][System.IO.Directory]::CreateDirectory((Join-Path $ctx.AppRoot 'MainApp'))
    # Компоненты поставлены набором IPA Downloader 4.3.3: версия ipatool-cpp не записана.
    [System.IO.File]::WriteAllText((Join-Path $ctx.AppRoot 'MainApp\ipatool-version.txt'), '4.3.3')
    $seen = @{ Url = $null }
    $rel = { param($tag, $digest) $box = $seen; $j = @{ tag_name = $tag; assets = @(
                @{ name = 'linux_amd64_ipatool-cpp.zip'; size = 5; browser_download_url = "https://github.com/x/y/releases/download/$tag/l.zip"; digest = ('sha256:' + ('f' * 64)) },
                @{ name = "$($plat)_ipatool-cpp.zip"; size = 1000; browser_download_url = "https://github.com/x/y/releases/download/$tag/w.zip"; digest = $digest }) } | ConvertTo-Json -Depth 4
        { param($url) $box.Url = $url; $j }.GetNewClosure() }
    $first = Test-DreddToolUpdate -Context $ctx -Fetch (& $rel '1.3.0' ('sha256:' + ('a' * 64)))
    Assert-Match $seen.Url 'repos/Sorvigolova/ipatool/releases/latest' 'ipatool updates must come from ipatool-cpp releases.'
    Assert-Equal $null $first.Current
    Assert-True $first.IsNewer 'without a recorded ipatool-cpp version the update must be offered once.'
    Assert-True $first.CanInstall
    Assert-Equal 'Tool' $first.Release.Kind
    Assert-Equal "$($plat)_ipatool-cpp.zip" $first.Release.Asset.Name
    Assert-Equal '4.3.3' (Get-DreddBundleVersion $ctx)
    [System.IO.File]::WriteAllText((Join-Path $ctx.AppRoot 'MainApp\ipatool-cpp-version.txt'), '1.3.0')
    $same = Test-DreddToolUpdate -Context $ctx -Fetch (& $rel '1.3.0' ('sha256:' + ('a' * 64)))
    Assert-True $same.Ok
    Assert-False $same.IsNewer 'same version reported as an update.'
    $newer = Test-DreddToolUpdate -Context $ctx -Fetch (& $rel '1.3.10' ('sha256:' + ('b' * 64)))
    Assert-True $newer.IsNewer '1.3.10 must be newer than 1.3.0.'
    $noSum = Test-DreddToolUpdate -Context $ctx -Fetch (& $rel '1.4.0' $null)
    Assert-False $noSum.CanInstall 'install without a checksum must be refused.'
    Assert-Equal 'NoChecksum' $noSum.Reason
    $noPlat = Test-DreddToolUpdate -Context $ctx -Fetch { '{"tag_name":"1.5.0","assets":[{"name":"linux_amd64_ipatool-cpp.zip","size":1,"browser_download_url":"https://e.com/a.zip","digest":"sha256:' + ('c' * 64) + '"}]}' }
    Assert-Equal 'NoAsset' $noPlat.Reason 'an archive of another platform must not be installed.'
    # С ipatool-cpp 1.3.3 в имени архива есть версия.
    $versioned = Test-DreddToolUpdate -Context $ctx -Fetch { '{"tag_name":"1.3.4","assets":[{"name":"linux_amd64_ipatool-cpp-1.3.4.zip","size":1,"browser_download_url":"https://e.com/l.zip","digest":"sha256:' + ('c' * 64) + '"},{"name":"' + $plat + '_ipatool-cpp-1.3.4.zip","size":1,"browser_download_url":"https://e.com/w.zip","digest":"sha256:' + ('d' * 64) + '"}]}' }.GetNewClosure()
    Assert-True $versioned.CanInstall "versioned archive name not recognised: $($versioned.Reason)"
    Assert-Equal "$($plat)_ipatool-cpp-1.3.4.zip" $versioned.Release.Asset.Name
    # С 1.3.5 версия впереди, платформа через дефис (ipatool-cpp-1.3.5-windows-amd64.zip); чужая платформа и
    # «похожие» имена не подходят.
    $p2 = $plat -replace '_', '-'
    $v135 = Test-DreddToolUpdate -Context $ctx -Fetch { '{"tag_name":"1.3.5","assets":[{"name":"ipatool-cpp-1.3.5-linux-amd64.zip","size":1,"browser_download_url":"https://e.com/l.zip","digest":"sha256:' + ('c' * 64) + '"},{"name":"ipatool-cpp-1.3.5-' + $p2 + '.zip","size":1,"browser_download_url":"https://e.com/w.zip","digest":"sha256:' + ('d' * 64) + '"}]}' }.GetNewClosure()
    Assert-True $v135.CanInstall "1.3.5 archive name not recognised: $($v135.Reason)"
    Assert-Equal "ipatool-cpp-1.3.5-$p2.zip" $v135.Release.Asset.Name
    $pattern = & (Get-Module IPADredd.Core) { param($c) Get-DreddToolAssetPattern $c } $ctx
    foreach ($bad in "ipatool-cpp-1.3.5-linux-amd64.zip", "ipatool-cpp-$p2.zip", "ipatool-cpp-1.3.5-$p2.zip.sig", "x-ipatool-cpp-1.3.5-$p2.zip") {
        Assert-False ($bad -match $pattern) "must not match: $bad"
    }
    $off =Test-DreddToolUpdate -Context $ctx -Fetch { throw 'The remote name could not be resolved' }
    Assert-False $off.Ok
}

Test 'Web: GitHub 502 is retried, then reported briefly' {
    $env:IPADREDD_FAST_RETRY = '1'
    try {
        $timeout = New-Object System.Net.WebException('The operation has timed out', 'Timeout')
        Assert-True (Test-DreddTransientWebError $timeout) 'timeout must be retried.'
        Assert-True (Test-DreddTransientWebError (New-Object System.Management.Automation.MethodInvocationException('Exception calling "GetResponse"', $timeout))) 'wrapped error must be unwrapped.'
        Assert-False (Test-DreddTransientWebError (New-Object System.InvalidOperationException('x'))) 'other errors must not be retried.'
        Assert-Equal 'Timeout' (Get-DreddWebErrorText (New-Object System.Management.Automation.MethodInvocationException('Exception calling "GetResponse" with "0" argument(s)', $timeout)))
        # Реальный ответ 502 от локального сервера: две ошибки, затем успех.
        $listener = New-Object System.Net.HttpListener
        $port = Get-Random -Minimum 20000 -Maximum 60000
        $listener.Prefixes.Add("http://127.0.0.1:$port/"); $listener.Start()
        $job = [powershell]::Create().AddScript({
            param($l)
            for ($i = 0; $i -lt 3; $i++) {
                $c = $l.GetContext()
                $c.Response.StatusCode = $(if ($i -lt 2) { 502 } else { 200 })
                $b = [System.Text.Encoding]::UTF8.GetBytes($(if ($i -lt 2) { 'bad gateway' } else { 'hello' }))
                $c.Response.OutputStream.Write($b, 0, $b.Length); $c.Response.Close()
            }
        }).AddArgument($listener)
        $h = $job.BeginInvoke()
        try {
            $t = Invoke-DreddWebText -Url "http://127.0.0.1:$port/x" -Retries 3
            Assert-Equal 'hello' $t
        } finally { [void]$h.AsyncWaitHandle.WaitOne(5000); $listener.Stop(); $job.Dispose() }
        $listener2 = New-Object System.Net.HttpListener
        $listener2.Prefixes.Add("http://127.0.0.1:$($port + 1)/"); $listener2.Start()
        $job2 = [powershell]::Create().AddScript({ param($l) for ($i = 0; $i -lt 2; $i++) { $c = $l.GetContext(); $c.Response.StatusCode = 502; $c.Response.Close() } }).AddArgument($listener2)
        $h2 = $job2.BeginInvoke()
        try {
            $err = $null
            try { [void](Invoke-DreddWebText -Url "http://127.0.0.1:$($port + 1)/x" -Retries 1) } catch { $err = $_.Exception }
            Assert-True ($null -ne $err) 'persistent 502 must fail after retries.'
            Assert-Equal 'HTTP 502' (Get-DreddWebErrorText $err)
        } finally { [void]$h2.AsyncWaitHandle.WaitOne(5000); $listener2.Stop(); $job2.Dispose() }
    } finally { Remove-Item Env:\IPADREDD_FAST_RETRY -ErrorAction SilentlyContinue }
}

Test 'Tool update: checksum is enforced, files replaced with a backup' {
    $ctx = New-TestContext
    $ctx.Binaries.RootSource = 'app'
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($plat)
    $old = Join-Path $plat 'ipatool-cpp-windows-amd64.cmd'
    [System.IO.File]::WriteAllText($old, "@echo ipatool old`r`n")
    [System.IO.File]::WriteAllText((Join-Path $ctx.AppRoot 'MainApp\ipatool-version.txt'), '4.3.3')
    # Архив релиза ipatool-cpp: один файл в корне, без папок MainApp/<платформа>.
    $dir = Join-Path $TestRoot ('rel_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    [void][System.IO.Directory]::CreateDirectory((Join-Path $dir 'src'))
    [System.IO.File]::WriteAllText((Join-Path $dir 'src\ipatool-cpp-windows-amd64.cmd'), "@echo ipatool-cpp test build`r`n")
    $zip = Join-Path $dir 'windows_amd64_ipatool-cpp.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $dir 'src'), $zip)
    $sha = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    $release = [pscustomobject]@{ Tag = '9.9.9'; Version = '9.9.9'; Url = ''; Kind = 'Tool'; Asset = [pscustomobject]@{ Name = 'a.zip'; Url = 'https://example.com/a.zip'; Size = 1; Sha256 = ('0' * 64) } }
    $bad = Install-DreddToolUpdate -Context $ctx -Release $release -ZipPath $zip
    Assert-Equal 'Err.UpdateChecksum' $bad.ErrorKey
    Assert-Match ([System.IO.File]::ReadAllText($old)) 'old' 'file replaced despite a checksum mismatch.'
    $release.Asset.Sha256 = $sha
    $ok = Install-DreddToolUpdate -Context $ctx -Release $release -ZipPath $zip
    Assert-True $ok.Ok "install failed: $($ok.ErrorKey) $($ok.Message)"
    Assert-Match ([System.IO.File]::ReadAllText($old)) 'test build' 'ipatool not replaced.'
    Assert-Match ([System.IO.File]::ReadAllText((Join-Path $ctx.AppRoot 'MainApp_previous\windows_amd64\ipatool-cpp-windows-amd64.cmd'))) 'old' 'no backup of the previous ipatool.'
    Assert-Equal '9.9.9' (Get-DreddToolVersion $ctx)
    Assert-Equal '4.3.3' (Get-DreddBundleVersion $ctx) 'ipatool update must not change the bundle version.'
    Assert-Equal 0 @([System.IO.Directory]::GetDirectories($ctx.TempRoot, 'update_*')).Count 'update temp folder not cleaned.'
    # С 1.3.4 файл внутри с версией (ipatool-cpp-1.3.4-windows-amd64.exe): заменяет прежний, а не ложится рядом.
    $dir2 = Join-Path $TestRoot ('rel_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    [void][System.IO.Directory]::CreateDirectory((Join-Path $dir2 'src'))
    [System.IO.File]::WriteAllText((Join-Path $dir2 'src\ipatool-cpp-9.9.10-windows-amd64.cmd'), "@echo ipatool-cpp versioned build`r`n")
    $zip2 = Join-Path $dir2 'windows_amd64_ipatool-cpp-9.9.10.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $dir2 'src'), $zip2)
    $release2 = [pscustomobject]@{ Tag = '9.9.10'; Version = '9.9.10'; Url = ''; Kind = 'Tool'; Asset = [pscustomobject]@{ Name = 'b.zip'; Url = 'https://example.com/b.zip'; Size = 1; Sha256 = (Get-FileHash $zip2 -Algorithm SHA256).Hash.ToLowerInvariant() } }
    $ok2 = Install-DreddToolUpdate -Context $ctx -Release $release2 -ZipPath $zip2
    Assert-True $ok2.Ok "versioned install failed: $($ok2.ErrorKey) $($ok2.Message)"
    Assert-Match ([System.IO.File]::ReadAllText($old)) 'versioned build' 'versioned ipatool must replace the existing file.'
    Assert-Equal 1 @([System.IO.Directory]::GetFiles($plat, 'ipatool*')).Count 'versioned ipatool left a second copy next to the old one.'
    Assert-Equal '9.9.10' (Get-DreddToolVersion $ctx)
}

Test 'First run without binaries: components installed from the release archive' {
    $ctx = New-TestContext
    $ctx.Binaries = [pscustomobject]@{ Root = $null; RootSource = $null; Ipatool = $null; IdeviceInstaller = $null; IdeviceId = $null; IdeviceInfo = $null; MissingDlls = @(); Candidates = @(); Notes = @() }
    $dir = Join-Path $TestRoot ('setup_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $zip = New-FakeToolRelease -Dir $dir
    # В архиве релиза рядом с ipatool лежат инструменты устройств и DLL:
    Remove-Item $zip
    $plat = Join-Path $dir 'src\IPA_Downloader_9.9.9\MainApp\windows_amd64'
    foreach ($f in 'ideviceinstaller.exe', 'idevice_id.exe', 'libplist-2.0.dll') { [System.IO.File]::WriteAllText((Join-Path $plat $f), 'x') }
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $dir 'src'), $zip)
    $chk = Test-DreddToolUpdate -Context $ctx -Fetch { '{"tag_name":"9.9.9","assets":[{"name":"a.zip","size":1,"browser_download_url":"https://example.com/a.zip","digest":"sha256:' + ('c' * 64) + '"}]}' }
    Assert-True $chk.NeedsSetup
    Assert-True $chk.CanInstall 'setup must be possible without an own MainApp.'
    $release = [pscustomobject]@{ Tag = '9.9.9'; Version = '9.9.9'; Url = ''; Asset = [pscustomobject]@{ Name = 'a.zip'; Url = 'https://example.com/a.zip'; Size = 1; Sha256 = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant() } }
    $r = Install-DreddToolUpdate -Context $ctx -Release $release -ZipPath $zip
    Assert-True $r.Ok "setup failed: $($r.ErrorKey) $($r.Message)"
    foreach ($f in 'ipatool-cpp-windows-amd64.cmd', 'ideviceinstaller.exe', 'idevice_id.exe', 'libplist-2.0.dll') {
        Assert-True ([System.IO.File]::Exists((Join-Path $ctx.AppRoot "MainApp\windows_amd64\$f"))) "$f not installed."
    }
    Assert-False ([System.IO.Directory]::Exists((Join-Path $ctx.AppRoot 'MainApp_previous'))) 'first setup must not create a backup.'
    Assert-Equal '9.9.9' (Get-DreddBundleVersion $ctx)
    Assert-Equal $null (Get-DreddToolVersion $ctx) 'after setup the ipatool-cpp version is unknown, so its update is offered next.'
}

function New-FakeIpatoolExe {
    # Настоящий маленький exe: печатает "ipatool-cpp fake <Text>" — по выводу видно, какой файл реально запущен.
    param([string]$Path, [string]$Text)
    $cls = 'FakeIpatool' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $src = "public static class $cls { public static void Main() { System.Console.WriteLine(""ipatool-cpp fake $Text""); } }"
    Add-Type -TypeDefinition $src -OutputAssembly $Path -OutputType ConsoleApplication
}

Test 'ipatool file choice: canonical name first, then the highest version, never just the first by name' {
    $canon = 'C:\x\ipatool-cpp-windows-amd64.exe'; $v134 = 'C:\x\ipatool-cpp-1.3.4-windows-amd64.exe'; $v1310 = 'C:\x\ipatool-cpp-1.3.10-windows-amd64.exe'
    Assert-Equal $canon (Select-DreddIpatoolFile -Files @($v134, $canon)) 'the canonical name must win over a versioned one.'
    Assert-Equal $v134 (Select-DreddIpatoolFile -Files @($v134))
    Assert-Equal $v1310 (Select-DreddIpatoolFile -Files @($v134, $v1310)) '1.3.10 is newer than 1.3.4.'
    Assert-Equal 'C:\x\ipatool.exe' (Select-DreddIpatoolFile -Files @('C:\x\ipatool.exe'))
    Assert-Equal $null (Select-DreddIpatoolFile -Files @())
    # Папка нового пользователя 4.7.0: файл из набора 4.5.0 (с версией) и файл обновления (каноническое имя).
    $app = Join-Path $TestRoot ('pick_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $plat = Join-Path $app 'MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($plat)
    foreach ($n in 'ipatool-cpp-1.3.4-windows-amd64.exe', 'ipatool-cpp-windows-amd64.exe') { [System.IO.File]::WriteAllText((Join-Path $plat $n), 'x') }
    $b = Find-DreddBinaries -AppRoot $app
    Assert-Equal 'ipatool-cpp-windows-amd64.exe' ([System.IO.Path]::GetFileName($b.Ipatool)) 'Find-DreddBinaries picked the bundle file instead of the updated one.'
    Assert-Match ($b.Notes -join ' ') 'several ipatool files' 'duplicates must be visible in diagnostics.'
}

Test 'First run with the 4.5.0 bundle layout: ipatool is saved under the canonical name' {
    $ctx = New-TestContext
    $ctx.Binaries = [pscustomobject]@{ Root = $null; RootSource = $null; Ipatool = $null; IdeviceInstaller = $null; IdeviceId = $null; IdeviceInfo = $null; MissingDlls = @(); Candidates = @(); Notes = @() }
    $dir = Join-Path $TestRoot ('setup45_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $src = Join-Path $dir 'src\IPA_Downloader_9.9.9\MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($src)
    # Как в IPA Downloader 4.5.0: ipatool-cpp-1.3.4-windows-amd64.exe.
    [System.IO.File]::WriteAllText((Join-Path $src 'ipatool-cpp-9.9.9-windows-amd64.cmd'), "@echo ipatool-cpp bundle build`r`n")
    foreach ($f in 'ideviceinstaller.exe', 'idevice_id.exe') { [System.IO.File]::WriteAllText((Join-Path $src $f), 'x') }
    $zip = Join-Path $dir 'release.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $dir 'src'), $zip)
    $release = [pscustomobject]@{ Tag = '9.9.9'; Version = '9.9.9'; Url = ''; Asset = [pscustomobject]@{ Name = 'a.zip'; Url = 'https://example.com/a.zip'; Size = 1; Sha256 = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant() } }
    $r = Install-DreddToolUpdate -Context $ctx -Release $release -ZipPath $zip
    Assert-True $r.Ok "setup failed: $($r.ErrorKey) $($r.Message)"
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    $names = @([System.IO.Directory]::GetFiles($plat, 'ipatool*') | ForEach-Object { [System.IO.Path]::GetFileName($_) })
    Assert-Equal 1 $names.Count "expected one ipatool, got: $($names -join ', ')"
    Assert-Equal 'ipatool-cpp-windows-amd64.cmd' $names[0] 'setup must save ipatool under the canonical name, like updates do.'
    foreach ($f in 'ideviceinstaller.exe', 'idevice_id.exe') { Assert-True ([System.IO.File]::Exists((Join-Path $plat $f))) "$f not installed." }
    Assert-False ([System.IO.Directory]::Exists((Join-Path $ctx.AppRoot 'MainApp_previous'))) 'first setup must not create a backup.'
}

Test 'ipatool update over a bundle install: one canonical file remains and the new build runs after restart' {
    $ctx = New-TestContext
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($plat)
    # Состояние нового пользователя 4.7.0: набор 4.5.0 положил файл с версией, обновление — каноническое имя рядом.
    New-FakeIpatoolExe -Path (Join-Path $plat 'ipatool-cpp-1.3.4-windows-amd64.exe') -Text 'bundle 1.3.4'
    New-FakeIpatoolExe -Path (Join-Path $plat 'ipatool-cpp-windows-amd64.exe') -Text 'update 1.3.4'
    [System.IO.File]::WriteAllText((Join-Path $ctx.AppRoot 'MainApp\ipatool-cpp-version.txt'), '1.3.4')
    $ctx.Binaries = Find-DreddBinaries -AppRoot $ctx.AppRoot
    Assert-Equal 'app' $ctx.Binaries.RootSource
    Assert-Match (Invoke-DreddProcess -FilePath $ctx.Binaries.Ipatool -TimeoutSec 20).Output 'update 1\.3\.4' 'with both files the updated ipatool must run, not the bundle one.'

    $dir = Join-Path $TestRoot ('rel_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $src = Join-Path $dir 'src'
    [void][System.IO.Directory]::CreateDirectory($src)
    New-FakeIpatoolExe -Path (Join-Path $src 'ipatool-cpp-9.9.20-windows-amd64.exe') -Text 'new 9.9.20'
    $zip = Join-Path $dir 'windows_amd64_ipatool-cpp-9.9.20.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($src, $zip)
    $release = [pscustomobject]@{ Tag = '9.9.20'; Version = '9.9.20'; Url = ''; Kind = 'Tool'; Asset = [pscustomobject]@{ Name = 'w.zip'; Url = 'https://example.com/w.zip'; Size = 1; Sha256 = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant() } }
    $ok = Install-DreddToolUpdate -Context $ctx -Release $release -ZipPath $zip
    Assert-True $ok.Ok "update failed: $($ok.ErrorKey) $($ok.Message)"

    $left = @([System.IO.Directory]::GetFiles($plat, 'ipatool*') | ForEach-Object { [System.IO.Path]::GetFileName($_) })
    Assert-Equal 1 $left.Count "duplicates left after the update: $($left -join ', ')"
    Assert-Equal 'ipatool-cpp-windows-amd64.exe' $left[0]
    $bak = Join-Path $ctx.AppRoot 'MainApp_previous\windows_amd64'
    foreach ($n in 'ipatool-cpp-1.3.4-windows-amd64.exe', 'ipatool-cpp-windows-amd64.exe') { Assert-True ([System.IO.File]::Exists((Join-Path $bak $n))) "$n not kept in MainApp_previous." }
    # «Перезапуск программы»: заново найти компоненты и запустить то, что выбрано.
    $after = Find-DreddBinaries -AppRoot $ctx.AppRoot
    $run = Invoke-DreddProcess -FilePath $after.Ipatool -TimeoutSec 20
    Assert-Match $run.Output 'new 9\.9\.20' "after the update a different ipatool runs: $($run.Output)"
    Assert-Equal '9.9.20' (Get-DreddToolVersion $ctx)
}

function New-FakeToolUpdate {
    # Архив релиза ipatool-cpp с одним .cmd внутри и описание релиза для Install-DreddToolUpdate.
    param([string]$Version, [string]$Text)
    $dir = Join-Path $TestRoot ('rel_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    [void][System.IO.Directory]::CreateDirectory((Join-Path $dir 'src'))
    [System.IO.File]::WriteAllText((Join-Path $dir "src\ipatool-cpp-$Version-windows-amd64.cmd"), "@echo $Text`r`n")
    $zip = Join-Path $dir "windows_amd64_ipatool-cpp-$Version.zip"
    [System.IO.Compression.ZipFile]::CreateFromDirectory((Join-Path $dir 'src'), $zip)
    $release = [pscustomobject]@{ Tag = $Version; Version = $Version; Url = ''; Kind = 'Tool'; Asset = [pscustomobject]@{ Name = 'w.zip'; Url = 'https://example.com/w.zip'; Size = 1; Sha256 = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant() } }
    return [pscustomobject]@{ Zip = $zip; Release = $release }
}

Test 'ipatool update that cannot replace the file leaves everything as it was' {
    $ctx = New-TestContext
    $ctx.Binaries.RootSource = 'app'
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($plat)
    $versioned = Join-Path $plat 'ipatool-cpp-1.3.4-windows-amd64.cmd'
    $canonical = Join-Path $plat 'ipatool-cpp-windows-amd64.cmd'
    [System.IO.File]::WriteAllText($versioned, "@echo ipatool old bundle`r`n")
    [System.IO.File]::WriteAllText($canonical, "@echo ipatool old canonical`r`n")
    $u = New-FakeToolUpdate -Version '9.9.30' -Text 'ipatool-cpp new build'
    # Файл можно прочитать, но нельзя удалить или переименовать: атомарная подмена не пройдёт.
    $lock = [System.IO.File]::Open($canonical, 'Open', 'Read', 'Read')
    try { $r = Install-DreddToolUpdate -Context $ctx -Release $u.Release -ZipPath $u.Zip } finally { $lock.Dispose() }
    Assert-False $r.Ok 'update must fail when the file cannot be replaced.'
    Assert-Equal 'Err.UpdateInstall' $r.ErrorKey
    # Текст ошибки .NET зависит от языка Windows: английский или русский.
    Assert-Match $r.Message '(used by another process|используется другим процессом|занят другим процессом)' "the failure must come from the locked file, got: $($r.Message)"
    Assert-Match ([System.IO.File]::ReadAllText($versioned)) 'old bundle' 'the versioned file was changed despite the failure.'
    Assert-Match ([System.IO.File]::ReadAllText($canonical)) 'old canonical' 'the canonical file was changed despite the failure.'
    Assert-Equal 2 @([System.IO.Directory]::GetFiles($plat, 'ipatool*')).Count
    Assert-False ([System.IO.File]::Exists((Join-Path $plat '~ipatool.new'))) 'the staging copy must be removed on failure.'
    Assert-Equal $null (Get-DreddToolVersion $ctx) 'the version file must not change on failure.'
}

Test 'ipatool survives the process being killed at any moment of the replacement' {
    $ctx = New-TestContext
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    $bak = Join-Path $ctx.AppRoot 'MainApp_previous\windows_amd64'
    $build = Join-Path $TestRoot ('kill_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    [void][System.IO.Directory]::CreateDirectory($build)
    $oldExe = Join-Path $build 'old.exe'; $dupExe = Join-Path $build 'dup.exe'; $newExe = Join-Path $build 'ipatool-cpp-9.9.40-windows-amd64.exe'
    New-FakeIpatoolExe -Path $oldExe -Text 'old'
    New-FakeIpatoolExe -Path $dupExe -Text 'bundle'
    New-FakeIpatoolExe -Path $newExe -Text 'new'
    # Новый файл большой (256 МБ) и заполнен случайными байтами: копирование занимает сотни миллисекунд, и недописанная
    # копия отличается от целой. Нули не годятся: Windows заранее выделяет весь размер, и обрывок из нулей совпал бы с целым.
    $rnd = New-Object System.Random 42
    $buf = New-Object byte[] (4MB)
    $fs = [System.IO.File]::Open($newExe, 'Append', 'Write')
    try { for ($k = 0; $k -lt 64; $k++) { $rnd.NextBytes($buf); $fs.Write($buf, 0, $buf.Length) } } finally { $fs.Dispose() }
    $valid = @{}
    foreach ($p in @($oldExe, $dupExe, $newExe)) { $valid[(Get-FileHash $p -Algorithm SHA256).Hash] = $true }
    $goMarker = Join-Path $build 'go.txt'; $doneMarker = Join-Path $build 'done.txt'
    $child = Join-Path $build 'child.ps1'
    # Дочерний процесс пишет в маркеры отметки QPC (общие для всех процессов) прямо до и после замены.
    [System.IO.File]::WriteAllText($child, @'
param($Module, $Source, $Plat, $Bak, $Go, $Done)
Import-Module $Module -DisableNameChecking
& (Get-Module IPADredd.Core) {
    param($s, $p, $b, $go, $done)
    $j = New-Object System.Collections.Generic.List[object]
    [System.IO.File]::WriteAllText($go, [string][System.Diagnostics.Stopwatch]::GetTimestamp())
    [void](Install-DreddIpatoolBinary -SourcePath $s -PlatformDir $p -BackupDir $b -Journal $j)
    [System.IO.File]::WriteAllText($done, [string][System.Diagnostics.Stopwatch]::GetTimestamp())
} $Source $Plat $Bak $Go $Done
'@, (New-Object System.Text.UTF8Encoding($true)))
    $module = Join-Path $appRoot 'src/Core/IPADredd.Core.psm1'
    $readTicks = { param($f) for ($k = 0; $k -lt 200; $k++) { try { $t = [System.IO.File]::ReadAllText($f); if ($t) { return [long]$t } } catch { }; Start-Sleep -Milliseconds 1 }; return $null }
    $run = {
        param([long]$KillAtTicks)   # через сколько тиков QPC после «go» убить; -1 — не убивать
        if ([System.IO.Directory]::Exists($plat)) { [System.IO.Directory]::Delete($plat, $true) }
        if ([System.IO.Directory]::Exists($bak)) { [System.IO.Directory]::Delete($bak, $true) }
        [void][System.IO.Directory]::CreateDirectory($plat)
        [System.IO.File]::Copy($oldExe, (Join-Path $plat 'ipatool-cpp-windows-amd64.exe'))
        [System.IO.File]::Copy($dupExe, (Join-Path $plat 'ipatool-cpp-1.3.4-windows-amd64.exe'))
        foreach ($m in @($goMarker, $doneMarker)) { if ([System.IO.File]::Exists($m)) { [System.IO.File]::Delete($m) } }
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$child`"", "`"$module`"", "`"$newExe`"", "`"$plat`"", "`"$bak`"", "`"$goMarker`"", "`"$doneMarker`"" -WindowStyle Hidden -PassThru
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not [System.IO.File]::Exists($goMarker) -and -not $p.HasExited -and $sw.ElapsedMilliseconds -lt 60000) { }
        $go = & $readTicks $goMarker
        $killedInside = $false
        if ($KillAtTicks -ge 0 -and $go) {
            while ([System.Diagnostics.Stopwatch]::GetTimestamp() -lt ($go + $KillAtTicks) -and -not $p.HasExited) { }
            if (-not $p.HasExited) { $p.Kill(); $killedInside = -not [System.IO.File]::Exists($doneMarker) }
        }
        [void]$p.WaitForExit(60000)
        $done = if ([System.IO.File]::Exists($doneMarker)) { & $readTicks $doneMarker } else { $null }
        return [pscustomobject]@{ Go = $go; Done = $done; KilledInside = $killedInside }
    }
    # Без убийства: сколько длится сама замена (по отметкам изнутри дочернего процесса).
    $full = & $run -1
    Assert-True ($full.Go -and $full.Done) 'the child did not report its timestamps.'
    Assert-Equal 'new' ((Invoke-DreddProcess -FilePath (Find-DreddBinaries -AppRoot $ctx.AppRoot).Ipatool -TimeoutSec 20).Output -replace '^ipatool-cpp fake ', '').Trim() 'an uninterrupted replacement must end with the new build.'
    $span = $full.Done - $full.Go
    $spanMs = [int]($span * 1000 / [System.Diagnostics.Stopwatch]::Frequency)
    # 12 убийств равномерно внутри замены (от 3% до 97% её длительности).
    $outcomes = @{}; $inside = 0
    for ($i = 0; $i -lt 12; $i++) {
        $frac = 0.03 + 0.94 * $i / 11
        $res = & $run ([long]($span * $frac))
        if ($res.KilledInside) { $inside++ }
        $b = Find-DreddBinaries -AppRoot $ctx.AppRoot
        $at = '{0:P0} of {1} ms' -f $frac, $spanMs
        Assert-True ([bool]$b.Ipatool) "killed at $($at): no ipatool left in MainApp."
        $h = (Get-FileHash $b.Ipatool -Algorithm SHA256).Hash
        Assert-True $valid.ContainsKey($h) "killed at $($at): $([System.IO.Path]::GetFileName($b.Ipatool)) is a partial file."
        $out = (Invoke-DreddProcess -FilePath $b.Ipatool -TimeoutSec 20).Output
        Assert-Match $out 'ipatool-cpp fake (old|new)' "killed at $($at): the chosen ipatool does not run correctly: $out"
        $outcomes[$out.Trim()] = 1 + [int]$outcomes[$out.Trim()]
    }
    Write-Host ("    replacement took {0} ms; killed inside it: {1} of 12; after kills: {2}" -f $spanMs, $inside, (($outcomes.Keys | Sort-Object | ForEach-Object { "$_ ×$($outcomes[$_])" }) -join ', '))
    Assert-True ($inside -ge 6) "only $inside of 12 kills landed inside the replacement: the test would prove nothing."
}

Test 'Leftover staging file and a duplicate that cannot be moved do not break the update' {
    $ctx = New-TestContext
    $ctx.Binaries.RootSource = 'app'
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    [void][System.IO.Directory]::CreateDirectory($plat)
    $versioned = Join-Path $plat 'ipatool-cpp-1.3.4-windows-amd64.cmd'
    $canonical = Join-Path $plat 'ipatool-cpp-windows-amd64.cmd'
    [System.IO.File]::WriteAllText($versioned, "@echo ipatool old bundle`r`n")
    [System.IO.File]::WriteAllText($canonical, "@echo ipatool old canonical`r`n")
    # Остаток прерванной установки: недописанный файл. Выбор ipatool его не видит.
    [System.IO.File]::WriteAllText((Join-Path $plat '~ipatool.new'), 'partial garbage')
    Assert-Equal $null (Select-DreddIpatoolFile -Files @([System.IO.Directory]::GetFiles($plat, 'ipatool*') | Where-Object { $_ -like '*~*' }))
    $u = New-FakeToolUpdate -Version '9.9.31' -Text 'ipatool-cpp new build'
    $log = New-Object System.Collections.Generic.List[object]
    $lock = [System.IO.File]::Open($versioned, 'Open', 'Read', 'Read')
    try { $r = Install-DreddToolUpdate -Context $ctx -Release $u.Release -ZipPath $u.Zip -Reporter { param($m) $log.Add($m) }.GetNewClosure() } finally { $lock.Dispose() }
    Assert-True $r.Ok "a duplicate that cannot be moved must not fail the update: $($r.ErrorKey) $($r.Message)"
    Assert-Match ([System.IO.File]::ReadAllText($canonical)) 'new build' 'the canonical file was not replaced.'
    Assert-True ([System.IO.File]::Exists($versioned)) 'the locked duplicate stays in place.'
    Assert-True (@($log | Where-Object { $_.Level -eq 'Warning' -and $_.Message -like '*ipatool-cpp-1.3.4-windows-amd64.cmd*' }).Count -gt 0) 'the duplicate that stayed must be reported in the log.'
    Assert-False ([System.IO.File]::Exists((Join-Path $plat '~ipatool.new'))) 'the leftover staging file must be gone.'
    Assert-Equal '9.9.31' (Get-DreddToolVersion $ctx)
}

Test 'Older backups in MainApp_previous are kept, not overwritten' {
    $ctx = New-TestContext
    $ctx.Binaries.RootSource = 'app'
    $plat = Join-Path $ctx.AppRoot 'MainApp\windows_amd64'
    $bak = Join-Path $ctx.AppRoot 'MainApp_previous\windows_amd64'
    foreach ($d in @($plat, $bak)) { [void][System.IO.Directory]::CreateDirectory($d) }
    [System.IO.File]::WriteAllText((Join-Path $plat 'ipatool-cpp-windows-amd64.cmd'), "@echo ipatool current`r`n")
    [System.IO.File]::WriteAllText((Join-Path $bak 'ipatool-cpp-windows-amd64.cmd'), "@echo ipatool older backup`r`n")
    [System.IO.File]::WriteAllText((Join-Path $ctx.AppRoot 'MainApp\ipatool-cpp-version.txt'), '1.3.4')
    [System.IO.File]::WriteAllText((Join-Path $ctx.AppRoot 'MainApp_previous\ipatool-cpp-version.txt'), '1.0.0')
    $u = New-FakeToolUpdate -Version '9.9.50' -Text 'ipatool-cpp new build'
    $r = Install-DreddToolUpdate -Context $ctx -Release $u.Release -ZipPath $u.Zip
    Assert-True $r.Ok "update failed: $($r.ErrorKey) $($r.Message)"
    Assert-Match ([System.IO.File]::ReadAllText((Join-Path $bak 'ipatool-cpp-windows-amd64.cmd'))) 'current' 'MainApp_previous must hold the version that was just replaced.'
    # Маска Windows «x.cmd.*» находит и сам «x.cmd», поэтому имя проверяется регуляркой.
    $kept = @([System.IO.Directory]::GetFiles($bak) | Where-Object { [System.IO.Path]::GetFileName($_) -match '^ipatool-cpp-windows-amd64\.cmd\.\d{8}-\d{6}(-\d+)?$' })
    Assert-Equal 1 $kept.Count 'the older backup must be kept under a time-stamped name.'
    Assert-Match ([System.IO.File]::ReadAllText($kept[0])) 'older backup'
    Assert-Equal '1.3.4' (Get-Content (Join-Path $ctx.AppRoot 'MainApp_previous\ipatool-cpp-version.txt') -Raw).Trim()
    $keptVer = @([System.IO.Directory]::GetFiles((Join-Path $ctx.AppRoot 'MainApp_previous')) | Where-Object { [System.IO.Path]::GetFileName($_) -match '^ipatool-cpp-version\.txt\.\d{8}-\d{6}(-\d+)?$' })
    Assert-Equal 1 $keptVer.Count 'the older version file must be kept too.'
    Assert-Equal '1.0.0' (Get-Content $keptVer[0] -Raw).Trim()
}

Test 'ipatool file choice: equal versions do not depend on the input order' {
    $a = 'C:\x\ipatool-cpp-1.3.4-windows-amd64.exe'; $b = 'C:\x\ipatool-cpp-1.3.4-windows-amd64 (2).exe'
    $first = Select-DreddIpatoolFile -Files @($a, $b)
    Assert-Equal $first (Select-DreddIpatoolFile -Files @($b, $a)) 'the same files in another order gave another choice.'
    $c1 = 'C:\x\ipatool-cpp-windows-amd64.exe'; $c2 = 'C:\y\ipatool-cpp-windows-amd64.exe'
    Assert-Equal (Select-DreddIpatoolFile -Files @($c1, $c2)) (Select-DreddIpatoolFile -Files @($c2, $c1))
}

Test 'ipatool file choice: unrecognised versions never beat the canonical name; names are normalised' {
    $canon = 'C:\x\ipatool-cpp-windows-amd64.exe'
    $beta = 'C:\x\ipatool-cpp-1.3.4b-windows-amd64.exe'; $v134 = 'C:\x\ipatool-cpp-1.3.4-windows-amd64.exe'
    Assert-Equal $canon (Select-DreddIpatoolFile -Files @($beta, $canon)) '"1.3.4b" must not be taken for the canonical name.'
    Assert-Equal $v134 (Select-DreddIpatoolFile -Files @($beta, $v134)) 'a recognised version wins over an unrecognised one.'
    Assert-Equal $beta (Select-DreddIpatoolFile -Files @($beta, 'C:\x\ipatool.exe')) 'an unrecognised ipatool-cpp version still wins over other names.'
    Assert-Equal 'ipatool-cpp-windows-amd64.exe' (Get-DreddToolFileName 'ipatool-cpp-1.3.4b-windows-amd64.exe')
    Assert-Equal 'ipatool-cpp-windows-amd64.exe' (Get-DreddToolFileName 'ipatool-cpp-1.3.5-rc1-windows-amd64.exe')
    Assert-Equal 'ipatool-cpp-windows-amd64.exe' (Get-DreddToolFileName 'ipatool-cpp-1.3.4-windows-amd64.exe')
    Assert-Equal 'ipatool-cpp-macOS-arm64' (Get-DreddToolFileName 'ipatool-cpp-1.3.4-macOS-arm64')
    Assert-Equal 'ipatool-cpp-windows-amd64.exe' (Get-DreddToolFileName 'ipatool-cpp-windows-amd64.exe') 'the canonical name must stay as it is.'
    Assert-Equal 'ipatool-cpp-9.9.9-unknown.exe' (Get-DreddToolFileName 'ipatool-cpp-9.9.9-unknown.exe') 'without a known platform the name is not touched.'
}

Test 'Install: a device that briefly disappears is retried; a missing device gives a clear error' {
    $ctx = New-TestContext
    $ctx.Binaries.IdeviceId = Join-Path $fixtures 'fake-idevice_id.cmd'
    $ctx.Binaries.IdeviceInstaller = Join-Path $fixtures 'fake-ideviceinstaller.cmd'
    $ipa = Join-Path $ctx.AppRoot 'Test.ipa'; [System.IO.File]::WriteAllText($ipa, 'x')
    $flag = Join-Path $TestRoot ('flaky_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $env:FAKE_DEVICE_FLAKY = $flag
    try {
        $r = Install-DreddIpa -Context $ctx -IpaPath $ipa -UDID '00008110-000A1B2C3D4E5F60'
        Assert-True $r.Ok "install after a brief disconnect failed: $($r.ErrorKey) $($r.Message)"
    } finally { $env:FAKE_DEVICE_FLAKY = $null }
    $env:FAKE_NO_DEVICE = '1'
    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $r2 = Install-DreddIpa -Context $ctx -IpaPath $ipa -UDID '00008110-000A1B2C3D4E5F60'
        Assert-Equal 'Err.DeviceGone' $r2.ErrorKey
        Assert-True ($sw.Elapsed.TotalSeconds -lt 30) 'waiting for a missing device took too long.'
    } finally { $env:FAKE_NO_DEVICE = $null }
}

function New-DeviceContext {
    $ctx = New-TestContext
    $ctx.Binaries.IdeviceId = Join-Path $fixtures 'fake-idevice_id.cmd'
    $ctx.Binaries.IdeviceInfo = Join-Path $fixtures 'fake-ideviceinfo.cmd'
    $ctx.Binaries.IdeviceInstaller = Join-Path $fixtures 'fake-ideviceinstaller.cmd'
    return $ctx
}

Test 'Devices: Wi-Fi devices are found with -n; a device on cable and Wi-Fi is listed once as cable' {
    $ctx = New-DeviceContext
    $env:FAKE_WIFI_DEVICE = '1'
    try {
        $r = Get-DreddDevices -Context $ctx
        Assert-True $r.Ok "scan failed: $($r.ErrorKey)"
        Assert-Equal 2 @($r.Devices).Count 'USB + Wi-Fi devices expected.'
        $usb = $r.Devices | Where-Object { $_.UDID -eq '00008110-000A1B2C3D4E5F60' }
        $wifi = $r.Devices | Where-Object { $_.UDID -eq '00008030-00112233445566AA' }
        Assert-Equal 'usb' $usb.Connection
        Assert-Equal 'network' $wifi.Connection
        Assert-Equal 'Test iPad' $wifi.Name 'Wi-Fi device info must be read with -n.'
        Assert-Equal '16.7' $wifi.iOSVersion
        Assert-Equal 128000000000 $usb.DiskTotal 'storage of the cable device'
        Assert-Equal 41200000000 $usb.DiskFree
        Assert-Equal 20000000000 $wifi.DiskFree 'storage over Wi-Fi must be read with -n.'
        $env:FAKE_WIFI_DEVICE = 'both'
        $r2 = Get-DreddDevices -Context $ctx
        Assert-Equal 1 @($r2.Devices).Count 'a device visible by cable and Wi-Fi must be listed once.'
        Assert-Equal 'usb' $r2.Devices[0].Connection
    } finally { $env:FAKE_WIFI_DEVICE = $null }
    Assert-Equal 2 @(ConvertFrom-DreddUdidList "00008110-000A1B2C3D4E5F60 (USB)`r`n00008030-00112233445566AA (Network)`r`nERROR: x").Count
}

Test 'Uninstall from the device: bundle id passed, ERROR text is a failure, bad bundle id rejected' {
    $ctx = New-DeviceContext
    $env:FAKE_INSTALL_LOG = Join-Path $TestRoot ('uninst_' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
    try {
        $r = Uninstall-DreddApp -Context $ctx -BundleId 'com.example.fake' -UDID '00008110-000A1B2C3D4E5F60'
        Assert-True $r.Ok "uninstall failed: $($r.ErrorKey) $($r.Message)"
        Assert-True ([System.IO.File]::ReadAllText($env:FAKE_INSTALL_LOG) -match '-u 00008110-000A1B2C3D4E5F60 uninstall com\.example\.fake') 'ideviceinstaller arguments'
        $env:FAKE_UNINSTALL_FAIL = '1'
        $r2 = Uninstall-DreddApp -Context $ctx -BundleId 'com.example.fake' -UDID '00008110-000A1B2C3D4E5F60'
        Assert-True (-not $r2.Ok) 'ERROR in the output with exit code 0 must be a failure.'
        Assert-Equal 'Err.UninstallFailed' $r2.ErrorKey
        $r3 = Uninstall-DreddApp -Context $ctx -BundleId 'x & calc' -UDID '00008110-000A1B2C3D4E5F60'
        Assert-True (-not $r3.Ok) 'a bundle id with spaces and & must be rejected.'
    } finally { $env:FAKE_UNINSTALL_FAIL = $null; Remove-Item $env:FAKE_INSTALL_LOG -ErrorAction SilentlyContinue; $env:FAKE_INSTALL_LOG = $null }
}

Test 'Device model names: known iPhones by ProductType, unknown as is' {
    Assert-Equal 'iPhone 15 Pro Max' (ConvertTo-DreddModelName 'iPhone16,2')
    Assert-Equal 'iPhone 14 Pro' (ConvertTo-DreddModelName 'iPhone15,2')
    Assert-Equal 'iPad13,1' (ConvertTo-DreddModelName 'iPad13,1')
    Assert-Equal '' (ConvertTo-DreddModelName '')
}

Test 'Devices: disk usage parsing tolerates missing and odd keys' {
    $a = ConvertFrom-DreddDiskUsage "TotalDataCapacity: 100`r`nTotalDataAvailable: 40`r`n"
    Assert-Equal 100 $a.Total; Assert-Equal 40 $a.Free
    $b = ConvertFrom-DreddDiskUsage 'ERROR: Could not connect to lockdownd'
    Assert-Equal 0 $b.Total; Assert-Equal 0 $b.Free
    $c = ConvertFrom-DreddDiskUsage "TotalDiskCapacity: 10`nAmountDataAvailable: 50"
    Assert-Equal 0 $c.Free 'free space larger than the disk is nonsense.'
}

Test 'Install over Wi-Fi passes -n to ideviceinstaller' {
    $ctx = New-DeviceContext
    $ipa = Join-Path $ctx.AppRoot 'Test.ipa'; [System.IO.File]::WriteAllText($ipa, 'x')
    $log = Join-Path $TestRoot ('wifi_' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
    $env:FAKE_WIFI_DEVICE = '1'; $env:FAKE_INSTALL_LOG = $log
    try {
        $r = Install-DreddIpa -Context $ctx -IpaPath $ipa -UDID '00008030-00112233445566AA'
        Assert-True $r.Ok "Wi-Fi install failed: $($r.ErrorKey) $($r.Message)"
        Assert-Match ([System.IO.File]::ReadAllText($log)) '-u 00008030-00112233445566AA -n install' 'ideviceinstaller called without -n for a Wi-Fi device.'
    } finally { $env:FAKE_WIFI_DEVICE = $null; $env:FAKE_INSTALL_LOG = $null }
}

Test 'Wi-Fi: "Mux error" is retried without upgrade and reported as Wi-Fi, not as an untrusted device' {
    $ctx = New-DeviceContext
    $ipa = Join-Path $ctx.AppRoot 'Test.ipa'; [System.IO.File]::WriteAllText($ipa, 'x')
    $udid = '00008030-00112233445566AA'
    $log = Join-Path $TestRoot ('mux_' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
    $env:FAKE_WIFI_DEVICE = '1'; $env:FAKE_INSTALL_LOG = $log
    $env:FAKE_MUX_ONCE = Join-Path $TestRoot ('muxonce_' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    try {
        $r = Install-DreddIpa -Context $ctx -IpaPath $ipa -UDID $udid
        Assert-True $r.Ok "install after a sleeping Wi-Fi phone woke up failed: $($r.ErrorKey) $($r.Message)"
        Assert-NotMatch ([System.IO.File]::ReadAllText($log)) 'upgrade' 'upgrade must not be tried when the device does not respond.'
        $env:FAKE_MUX_ONCE = $null; $env:FAKE_MUX_ERROR = 'always'
        $r2 = Install-DreddIpa -Context $ctx -IpaPath $ipa -UDID $udid
        Assert-Equal 'Err.WifiUnreachable' $r2.ErrorKey
        Assert-Equal 'Err.WifiUnreachable' (Get-DreddDeviceApps -Context $ctx -Udid $udid).ErrorKey
    } finally { $env:FAKE_WIFI_DEVICE = $null; $env:FAKE_INSTALL_LOG = $null; $env:FAKE_MUX_ONCE = $null; $env:FAKE_MUX_ERROR = $null }
    Assert-Equal 'Err.DeviceGone' (Get-DreddDeviceErrorKey -Text 'Could not connect to lockdownd: Mux error. Exiting.' -Connection 'usb')
    Assert-Equal 'Err.NotTrusted' (Get-DreddDeviceErrorKey -Text 'ERROR: Could not connect to lockdownd: Pairing dialog response pending' -Connection 'network')
    Assert-Equal 'Err.NotTrusted' (Get-DreddDeviceErrorKey -Text 'Could not connect to lockdownd. Exiting.' -Connection 'usb')
    Assert-Equal $null (Get-DreddDeviceErrorKey -Text 'ERROR: APIInternalError' -Connection 'usb')
}

Test 'Device apps: XML with App Store IDs, text fallback, both text formats, unknown output' {
    $ctx = New-DeviceContext
    $udid = '00008110-000A1B2C3D4E5F60'
    $x = Get-DreddDeviceApps -Context $ctx -Udid $udid
    Assert-True $x.Ok "XML list failed: $($x.ErrorKey) $($x.Message)"
    Assert-Equal 'xml+meta' $x.Format
    Assert-Equal 2 @($x.Apps).Count
    $n = $x.Apps | Where-Object { $_.BundleId -eq 'com.example.newapp' }
    Assert-Equal '2222222' $n.ItemId 'App Store ID from iTunesMetadata not read.'
    Assert-Equal '2.0' $n.Version
    Assert-Equal 'Not Purchased' ($x.Apps | Where-Object { $_.BundleId -eq 'com.example.notpurchased' }).Name 'CFBundleName fallback.'
    $env:FAKE_APPS_FORMAT = 'text'
    try {
        $t = Get-DreddDeviceApps -Context $ctx -Udid $udid -Connection 'usb'
        Assert-True $t.Ok "text fallback failed: $($t.ErrorKey)"
        Assert-Equal 'text' $t.Format
        Assert-Equal 2 @($t.Apps).Count
        Assert-Equal '5.1' ($t.Apps | Where-Object { $_.BundleId -eq 'com.example.notpurchased' }).Version
        $env:FAKE_APPS_FORMAT = 'garbage'
        $g = Get-DreddDeviceApps -Context $ctx -Udid $udid -Connection 'usb'
        Assert-False $g.Ok 'unrecognized output must not look like an empty phone.'
        Assert-Equal 'Err.DeviceAppsFormat' $g.ErrorKey
    } finally { $env:FAKE_APPS_FORMAT = $null }
    $old = @(ConvertFrom-DreddDeviceAppsText "Total: 2 apps`r`nru.sberbank.app - Sber Online 15.4.1`r`ncom.example.x - My App 2 1.0")
    Assert-Equal 2 $old.Count 'ideviceinstaller 1.1.0 text format.'
    Assert-Equal 'My App 2' $old[1].Name
    Assert-Equal '1.0' $old[1].Version
    Assert-Equal 0 @(ConvertFrom-DreddDeviceAppsText "CFBundleIdentifier, CFBundleShortVersionString, CFBundleDisplayName`r`n").Count 'empty phone.'
    $env:FAKE_NO_DEVICE = '1'
    try { Assert-Equal 'Err.DeviceGone' (Get-DreddDeviceApps -Context $ctx -Udid $udid).ErrorKey } finally { $env:FAKE_NO_DEVICE = $null }
}

Test 'Device apps compared with purchases: App Store ID, bundle id, local IPA, outdated, unknown' {
    $apps = @(
        [pscustomobject]@{ Id = '1'; BundleId = 'com.a'; Version = '2.0'; Lookup = 'Found' },
        [pscustomobject]@{ Id = '2'; BundleId = 'com.b'; Version = '3.0'; Lookup = 'Found' },
        [pscustomobject]@{ Id = '3'; BundleId = 'com.c'; Version = '1.0'; Lookup = 'Found' },
        [pscustomobject]@{ Id = '4'; BundleId = ''; Version = ''; Lookup = 'Missing' },
        [pscustomobject]@{ Id = '5'; BundleId = ''; Version = ''; Lookup = 'Missing' })
    $device = @(
        [pscustomobject]@{ BundleId = 'COM.A'; Version = '2.0'; ItemId = $null },
        [pscustomobject]@{ BundleId = 'com.b'; Version = '2.9'; ItemId = $null },
        [pscustomobject]@{ BundleId = 'com.local'; Version = '1.0'; ItemId = $null })
    $m = Compare-DreddDeviceApps -Apps $apps -DeviceApps $device -LocalBundles @{ '4' = 'com.local' }
    Assert-Equal 'Installed' $m['1'].State 'bundle id match is case-insensitive.'
    Assert-Equal 'Outdated' $m['2'].State
    Assert-Equal '2.9' $m['2'].DeviceVersion
    Assert-Equal 'Missing' $m['3'].State
    Assert-Equal 'Installed' $m['4'].State 'bundle id of a downloaded IPA must be used for removed apps.'
    Assert-Equal 'Unknown' $m['5'].State 'without bundle id and App Store IDs the app must not be reported as missing.'
    # Устройство отдало App Store ID — тогда «нет ID» = «нет на устройстве» и без bundle id.
    $m2 = Compare-DreddDeviceApps -Apps $apps -DeviceApps @([pscustomobject]@{ BundleId = 'com.z'; Version = '1'; ItemId = '5' })
    Assert-Equal 'Installed' $m2['5'].State 'App Store ID match.'
    Assert-Equal 'Missing' $m2['4'].State
    # Запись, добавленная программой после установки, не делает неизвестное «отсутствующим».
    $m3 = Compare-DreddDeviceApps -Apps $apps -DeviceApps @([pscustomobject]@{ BundleId = ''; Version = '1'; ItemId = '3'; Synthetic = $true })
    Assert-Equal 'Installed' $m3['3'].State
    Assert-Equal 'Unknown' $m3['5'].State
}

Test 'Purchase row rules: device badge and the tabs/filters a purchase belongs to' {
    $found = [pscustomobject]@{ Id = '1'; Lookup = 'Found'; Version = '3.0'; MinIOS = '17.0'; LastErrorKey = '' }
    $gone = [pscustomobject]@{ Id = '2'; Lookup = 'Missing'; Version = ''; MinIOS = ''; LastErrorKey = '' }

    # Плашка: результат сравнения как есть; «Нужна iOS N» важнее «нет», но не важнее «стоит на телефоне».
    Assert-Equal 'Missing' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState 'Missing' -DeviceIos '17.4')
    Assert-Equal 'NeedIos' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState 'Missing' -DeviceIos '16.7')
    Assert-Equal 'NeedIos' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState 'Unknown' -DeviceIos '15.8')
    Assert-Equal 'NeedIos' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState '' -DeviceIos '16.0') 'known before the comparison: one ready device is enough.'
    Assert-Equal 'Installed' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState 'Installed' -DeviceIos '16.0') 'an installed app is never "needs iOS".'
    Assert-Equal 'Outdated' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState 'Outdated' -DeviceIos '16.0')
    Assert-Equal 'Missing' (Get-DreddPurchaseDeviceBadge -App $gone -DeviceState 'Missing' -DeviceIos '12.0') 'no minimum iOS known - no guess.'
    Assert-Equal 'Missing' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState 'Missing' -DeviceIos '') 'unknown device iOS - no guess.'
    Assert-Equal '' (Get-DreddPurchaseDeviceBadge -App $found -DeviceState '' -DeviceIos '17.0')

    $tabs = { param($app, $status, $state, $badge) (@(Get-DreddPurchaseTabs -App $app -Status $status -DeviceState $state -Badge $badge) | Sort-Object) -join ',' }
    Assert-Equal 'All,Available' (& $tabs $found 'Available' '' '')
    Assert-Equal 'All,Downloaded' (& $tabs $found 'Downloaded' '' '')
    Assert-Equal 'All,Downloaded,UpdateAvailable' (& $tabs $found 'UpdateAvailable' '' '') 'an outdated IPA is still a downloaded one.'
    Assert-Equal 'All,Failed,Problems' (& $tabs $found 'Failed' '' '')
    Assert-Equal 'All,Problems' (& $tabs $found 'Unverified' '' '')
    Assert-Equal 'All,NotInStore' (& $tabs $gone 'NotInStore' '' '')
    Assert-Equal 'All,Downloaded,NotInStore' (& $tabs $gone 'Downloaded' '' '') 'a removed app stays in "Not in App Store" after download.'
    Assert-Equal 'All,Failed,NotInStore,Problems' (& $tabs $gone 'Failed' '' '')
    # Устройство.
    Assert-Equal 'All,Available,NotOnDevice' (& $tabs $found 'Available' 'Missing' 'Missing')
    Assert-Equal 'All,Available,OnDevice' (& $tabs $found 'Available' 'Installed' 'Installed')
    Assert-Equal 'All,Available,DeviceOutdated,OnDevice' (& $tabs $found 'Available' 'Outdated' 'Outdated')
    Assert-Equal 'All,Available' (& $tabs $found 'Available' 'Unknown' 'Unknown') 'unmatched apps are neither on nor missing.'
    Assert-Equal 'All,Available,Incompatible,NotOnDevice' (& $tabs $found 'Available' 'Missing' 'NeedIos')
    Assert-Equal 'All,Available,Incompatible' (& $tabs $found 'Available' '' 'NeedIos')
    Assert-Equal 'All,Problems' (& $tabs $found '' '' '') 'no status yet - shown as a problem, never hidden.'

    # Главное действие строки: одна кнопка.
    Assert-Equal 'Install' (Get-DreddPurchaseRowAction -Status 'Available' -Badge 'Missing')
    Assert-Equal 'Install' (Get-DreddPurchaseRowAction -Status 'Downloaded' -Badge 'Missing') 'a downloaded IPA still has to be put on the phone.'
    Assert-Equal 'Install' (Get-DreddPurchaseRowAction -Status 'NotInStore' -Badge 'Unknown') 'unmatched apps can be installed.'
    Assert-Equal 'Update' (Get-DreddPurchaseRowAction -Status 'Available' -Badge 'Outdated')
    Assert-Equal 'None' (Get-DreddPurchaseRowAction -Status 'Available' -Badge 'Installed') 'installed and fresh - no button.'
    Assert-Equal 'None' (Get-DreddPurchaseRowAction -Status 'UpdateAvailable' -Badge 'Installed') 'an old IPA on the PC is not a reason to touch the phone.'
    Assert-Equal 'Blocked' (Get-DreddPurchaseRowAction -Status 'Available' -Badge 'NeedIos')
    # Телефона нет — работаем с компьютером.
    Assert-Equal 'Download' (Get-DreddPurchaseRowAction -Status 'Available' -Badge '')
    Assert-Equal 'Download' (Get-DreddPurchaseRowAction -Status 'UpdateAvailable' -Badge '')
    Assert-Equal 'Download' (Get-DreddPurchaseRowAction -Status 'Failed' -Badge '')
    Assert-Equal 'Download' (Get-DreddPurchaseRowAction -Status 'NotInStore' -Badge '')
    Assert-Equal 'Download' (Get-DreddPurchaseRowAction -Status 'Unverified' -Badge '')
    Assert-Equal 'None' (Get-DreddPurchaseRowAction -Status 'Downloaded' -Badge '')
}

Test 'App update: newer release, same version, foreign URL ignored, notes trimmed' {
    $ctx = New-TestContext
    $cur = Get-DreddVersion
    $json = { param($tag, $url, $body) $j = @{ tag_name = $tag; html_url = $url; body = $body } | ConvertTo-Json; { $j }.GetNewClosure() }
    $new = Test-DreddAppUpdate -Context $ctx -Fetch (& $json 'v99.0.0' 'https://evil.example.com/x' ("## What's new`n`n- **Wi-Fi** install`n" + ('x' * 900)))
    Assert-True $new.Ok
    Assert-True $new.IsNewer
    Assert-Equal '99.0.0' $new.Latest
    Assert-Equal 'https://github.com/PiloTDredd/IPA_PILOTDREDD/releases/latest' $new.Url 'a URL outside the release page must not be opened.'
    Assert-True ($new.Notes.Length -le 501) 'notes not trimmed.'
    Assert-Match $new.Notes "^What's new`n- Wi-Fi install" 'markdown headers/bold not removed.'
    $same = Test-DreddAppUpdate -Context $ctx -Fetch (& $json "v$cur" "https://github.com/PiloTDredd/IPA_PILOTDREDD/releases/tag/v$cur" '')
    Assert-False $same.IsNewer
    Assert-Match $same.Url "/releases/tag/v$cur$"
    $off = Test-DreddAppUpdate -Context $ctx -Fetch { throw 'offline' }
    Assert-False $off.Ok
    Assert-False $off.IsNewer
}

Test 'Free space: download refused before ipatool when the disk is too small' {
    $ctx = New-TestContext
    Assert-True (Test-DreddFreeSpace -Folders @($ctx.TempRoot) -ExpectedBytes 1MB).Ok 'a 1 MB app must fit.'
    $huge = 1024L * 1TB
    $s = Test-DreddFreeSpace -Folders @($ctx.TempRoot) -ExpectedBytes $huge
    Assert-False $s.Ok
    Assert-True ($s.NeedBytes -gt $huge)
    $log = Join-Path $TestRoot ('space_' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
    $r = Invoke-DreddDownload -Context $ctx -AppId '1234567' -AppName 'Fake App' -ExpectedBytes $huge
    Assert-False $r.Ok
    Assert-Equal 'Err.NoSpace' $r.Error.Key
    Assert-Equal 0 @([System.IO.Directory]::GetFiles($ctx.DownloadDir, '*.ipa')).Count
}

Test 'Icons: only App Store artwork URLs are downloaded' {
    $ctx = New-TestContext
    $n = Save-DreddIcons -Context $ctx -Apps @([pscustomobject]@{ Id = '1'; ArtworkUrl = 'https://evil.example.com/a/100x100bb.jpg' }, [pscustomobject]@{ Id = 'x'; ArtworkUrl = '' })
    Assert-Equal 0 $n
}

Test 'Login broken by Apple (status=301/204, redirect without location) is not reported as a wrong password' {
    foreach ($o in 'Login error: something went wrong (status=301)', 'Login error: something went wrong (status=204)', 'Login error: something went wrong (status=403)', 'Login error: something went wrong (status=404)', 'Login error: something went wrong (status=500)', 'Login error: redirect with no location header') {
        Assert-Equal 'Err.AppleLoginChanged' (Resolve-DreddToolError -Output $o).Key $o
    }
    Assert-Equal 'Err.BadCredentials' (Resolve-DreddToolError -Output 'Login error: incorrect password').Key
}

Test 'Queue state: saved per account, empty queue removes the file' {
    $ctx = New-TestContext
    $a = Get-DreddAccountKey 'a@example.com'; $b = Get-DreddAccountKey 'b@example.com'
    Save-DreddQueue -Context $ctx -Items @(
        [pscustomobject]@{ AppId = '111'; AppName = 'One'; VersionId = ''; VersionText = ''; Purchase = $false; InstallUdid = 'UDID-1'; InstallDevice = 'iPhone'; AccountKey = $a },
        [pscustomobject]@{ AppId = '222'; AppName = 'Two'; VersionId = '9'; VersionText = '2.0'; Purchase = $true; InstallUdid = ''; InstallDevice = ''; AccountKey = $b },
        [pscustomobject]@{ AppId = 'bad'; AppName = 'Bad'; AccountKey = $a })
    $mine = @(Read-DreddQueue -Context $ctx -AccountKey $a)
    Assert-Equal 1 $mine.Count 'queue of another account or invalid ID returned.'
    Assert-Equal 'UDID-1' $mine[0].InstallUdid 'install target lost.'
    Assert-Equal 2 @(Read-DreddQueue -Context $ctx).Count
    Assert-NotMatch ([System.IO.File]::ReadAllText((Join-Path $ctx.FilesDir 'Queue.json'))) 'example\.com' 'email stored in the queue file.'
    Save-DreddQueue -Context $ctx -Items @()
    Assert-False ([System.IO.File]::Exists((Join-Path $ctx.FilesDir 'Queue.json'))) 'empty queue must remove the file.'
}

Test 'Version comparison' {
    Assert-Equal -1 (Compare-DreddVersion '1.2' '1.10')
    Assert-Equal 0 (Compare-DreddVersion '2.0' '2.0.0')
    Assert-Equal 1 (Compare-DreddVersion '26.17.3' '26.9')
    Assert-Equal $null (Compare-DreddVersion '1.0b' '1.0')
}

# ---------------- Диагностика и локализация ----------------

Test 'Diagnostic report contains no email or Windows user name' {
    $ctx = New-TestContext
    $ctx.Settings['RemoteListBaseUrl'] = 'https://example.com/me@example.com/'
    $rep = New-DreddDiagnosticReport -Context $ctx
    Assert-NotMatch $rep '[\w.+-]{2,}@example\.com' 'email in report.'
    if ([Environment]::UserName.Length -ge 3) { Assert-NotMatch $rep ([regex]::Escape([Environment]::UserName)) 'user name in report.' }
    Assert-Match $rep '\[Checks\]'
}

Test 'Batch install: states, report grouped by reason, update-all selection' {
    $b = New-DreddBatch -Kind Update -DeviceName 'iPhone' -Udid 'U1' -Items @(
        [pscustomobject]@{ Id = '1'; Name = 'Telegram' }, [pscustomobject]@{ Id = '2'; Name = 'YouTube' },
        [pscustomobject]@{ Id = '3'; Name = 'Maps' }, [pscustomobject]@{ Id = '4'; Name = 'Notes' },
        [pscustomobject]@{ Id = '1'; Name = 'Telegram again' }
    ) -Skipped @([pscustomobject]@{ Id = '9'; Name = 'Old'; Reason = 'Needs iOS 18' })
    Assert-Equal 5 $b.Items.Count 'duplicate IDs are merged.'
    Assert-False (Test-DreddBatchDone $b)
    Assert-True (Set-DreddBatchItem -Batch $b -Id '1' -State Installed)
    Assert-False (Set-DreddBatchItem -Batch $b -Id '1' -State Failed -Reason 'x') 'a finished item is not changed again (a retry is a new batch).'
    Assert-False (Set-DreddBatchItem -Batch $b -Id '77' -State Installed) 'unknown ID.'
    [void](Set-DreddBatchItem -Batch $b -Id '2' -State Failed -Reason 'Not purchased')
    [void](Set-DreddBatchItem -Batch $b -Id '3' -State Failed -Reason 'Not purchased')
    Assert-True ($null -eq $b.FinishedAt) 'not finished while items are pending.'
    [void](Set-DreddBatchItem -Batch $b -Id '4' -State Cancelled -Reason 'ignored')
    Assert-True (Test-DreddBatchDone $b)
    Assert-True ($null -ne $b.FinishedAt)
    $r = Get-DreddBatchReport $b
    Assert-Equal 5 $r.Total; Assert-Equal 1 $r.Installed; Assert-Equal 2 $r.Failed; Assert-Equal 1 $r.Skipped; Assert-Equal 1 $r.Cancelled
    Assert-True $r.Done
    Assert-Equal 1 @($r.FailedGroups).Count 'same reason grouped.'
    Assert-Equal 'Not purchased' $r.FailedGroups[0].Reason
    Assert-Equal 'YouTube,Maps' ($r.FailedGroups[0].Names -join ',')
    Assert-Equal 'Needs iOS 18' $r.SkippedGroups[0].Reason
    Assert-Equal '2,3' ($r.FailedIds -join ',')
    Assert-Equal '' ($b.Items | Where-Object Id -eq '4').Reason 'cancelled items carry no reason.'

    $rows = @(
        [pscustomobject]@{ Id = '1'; Name = 'A'; Badge = 'Outdated'; Busy = $false }, [pscustomobject]@{ Id = '2'; Name = 'B'; Badge = 'Installed'; Busy = $false },
        [pscustomobject]@{ Id = '3'; Name = 'C'; Badge = 'Outdated'; Busy = $true }, [pscustomobject]@{ Id = '4'; Name = 'D'; Badge = 'NeedIos'; Busy = $false },
        [pscustomobject]@{ Id = '5'; Name = 'E'; Badge = 'Outdated'; Busy = $false }
    )
    Assert-Equal '1,5' ((Select-DreddUpdateAll $rows | ForEach-Object { $_.Id }) -join ',')
    Assert-Equal 0 @(Select-DreddUpdateAll @()).Count
}

Test 'Popular apps availability: lookup per region, file round trip, labels, remote update' {
    $ctx = New-TestContext
    $fetch = {
        param($url)
        $cc = if ($url -match 'country=(\w+)') { $Matches[1] } else { '' }
        $ids = switch ($cc) { 'ru' { @('686449807') } 'us' { @('686449807', '544007664') } default { @() } }
        $res = @($ids | ForEach-Object { '{"trackId":' + $_ + ',"trackName":"x"}' }) -join ','
        '{"resultCount":' + @($ids).Count + ',"results":[' + $res + ']}'
    }
    $ids = @('686449807', '544007664', '1111111111') + @(100006..100012 | ForEach-Object { [string]$_ })
    $r = Get-DreddAppsAvailability -Ids $ids -Countries @('ru', 'us') -Fetch $fetch
    Assert-True $r.Ok
    Assert-Equal 'ru,us' (@($r.Apps['686449807']) -join ',')
    Assert-Equal 'us' (@($r.Apps['544007664']) -join ',')
    Assert-Equal 0 @($r.Apps['1111111111']).Count
    $path = Get-DreddAvailabilityPath $ctx
    Save-DreddAppsAvailability -Path $path -Data $r
    $text = [System.IO.File]::ReadAllText($path)
    Assert-True (Test-DreddAvailabilityContent $text)
    Assert-True ($text.IndexOf('"544007664": "us"') -lt $text.IndexOf('"686449807": "ru,us"')) 'IDs sorted numerically.'
    $av = Read-DreddAppsAvailability -Context $ctx
    Assert-Equal 'Available' (Get-DreddAvailabilityLabel $av '686449807' 'RU').Label
    $o = Get-DreddAvailabilityLabel $av '544007664' 'ru'
    Assert-Equal 'OtherRegion' $o.Label; Assert-Equal 'us' ($o.Regions -join ',')
    Assert-Equal 'Removed' (Get-DreddAvailabilityLabel $av '1111111111').Label
    Assert-Equal '' (Get-DreddAvailabilityLabel $av '999').Label 'unchecked ID - no label.'
    Assert-Equal 'Available' (Get-DreddAvailabilityLabel $av '544007664' 'us').Label
    Assert-Equal '' (Get-DreddAvailabilityLabel $av '544007664' 'de').Label 'account region not checked - no guess.'
    Assert-Equal 'Removed' (Get-DreddAvailabilityLabel $av '1111111111' 'de').Label 'removed everywhere is still removed.'
    Assert-Equal '' (Get-DreddAvailabilityLabel $null '1').Label
    Assert-False (Test-DreddAvailabilityContent '<html>rate limited</html>')
    Assert-False (Test-DreddAvailabilityContent '{"Countries":["ru"],"Apps":{"1":""}}') 'too few apps.'

    # Загрузка списков: доступность берётся из AvailabilityUrl; битый ответ не затирает файл.
    $ctx.Settings['RemoteListBaseUrl'] = 'https://example.com/lists'
    $ctx.Settings['AvailabilityUrl'] = 'https://example.com/av.json'
    $st = @{ Body = $text.Replace('"1111111111": ""', '"1111111111": "ru"') }
    $remote = {
        param($url)
        if ($url -like '*AppsList.txt') { (@(1..12 | ForEach-Object { "App$($_): $(100000 + $_)" }) -join "`n") }
        elseif ($url -like '*Warning.txt') { '' }
        else { $st.Body }
    }
    $u = Update-DreddRemoteLists -Context $ctx -Fetch $remote
    Assert-True $u.AvailabilityUpdated
    Assert-Equal 'Available' (Get-DreddAvailabilityLabel (Read-DreddAppsAvailability -Context $ctx) '1111111111').Label
    $st.Body = '<html>oops</html>'
    $u = Update-DreddRemoteLists -Context $ctx -Fetch $remote
    Assert-False $u.AvailabilityUpdated
    Assert-True (@($u.Errors | Where-Object { $_ -match 'AppsAvailability' }).Count -eq 1)
    Assert-Equal 'Available' (Get-DreddAvailabilityLabel (Read-DreddAppsAvailability -Context $ctx) '1111111111').Label 'old file kept.'
}

Test 'Localization: RU and EN have the same keys; every key used in XAML and GUI code exists' {
    $ru = Get-DreddStrings -Language RU
    $en = Get-DreddStrings -Language EN
    $onlyRu = @($ru.Keys | Where-Object { -not $en.ContainsKey($_) })
    $onlyEn = @($en.Keys | Where-Object { -not $ru.ContainsKey($_) })
    Assert-Equal 0 ($onlyRu.Count + $onlyEn.Count) ("RU only: $($onlyRu -join ', '); EN only: $($onlyEn -join ', ')")
    $used = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($f in Get-ChildItem -LiteralPath (Join-Path $appRoot 'src/GUI') -Recurse -Filter '*.xaml') {
        $t = [System.IO.File]::ReadAllText($f.FullName)
        foreach ($m in [regex]::Matches($t, 'x:Uid="([^"]+)"')) { [void]$used.Add($m.Groups[1].Value) }
        foreach ($m in [regex]::Matches($t, '"@([A-Za-z][\w.]+)"')) { [void]$used.Add($m.Groups[1].Value) }
    }
    foreach ($f in @(Get-ChildItem -LiteralPath (Join-Path $appRoot 'src/GUI') -Recurse -Filter '*.ps1') + @(Get-Item (Join-Path $appRoot 'IPA_Dredd.ps1'))) {
        $t = [System.IO.File]::ReadAllText($f.FullName)
        foreach ($m in [regex]::Matches($t, "\b(?:T|TF)\s+'([A-Za-z][\w.]+)'")) { [void]$used.Add($m.Groups[1].Value) }
    }
    foreach ($p in 'Dashboard', 'Catalog', 'Downloads', 'Library', 'Devices', 'Accounts', 'Settings', 'Diagnostics') { [void]$used.Add("Page.$p.Title"); [void]$used.Add("Page.$p.Subtitle") }
    foreach ($s in 'Queued', 'Running', 'Done', 'Error', 'Cancelled') { [void]$used.Add("Status.$s") }
    foreach ($s in 'app', 'v4.2', 'v4.1', 'settings') { [void]$used.Add("Source.$s") }
    foreach ($s in 'Popular', 'Custom', 'AppStore', 'ID', 'Purchases', 'Script') { [void]$used.Add("Source.App.$s") }
    foreach ($s in 'Ready', 'NotTrusted', 'Error') { [void]$used.Add("Device.Status.$s") }
    foreach ($s in 'usb', 'network') { [void]$used.Add("Device.Conn.$s") }
    [void]$used.Add('Status.Step.wifiwait')
    foreach ($s in 'All', 'Available', 'Downloaded', 'UpdateAvailable', 'NotInStore', 'Problems', 'NotOnDevice', 'OnDevice', 'DeviceOutdated') { [void]$used.Add("Purchases.Tab.$s") }
    foreach ($c in (Get-DreddDiagnostics -Context (New-TestContext))) { [void]$used.Add("Diag.Check.$($c.Id)"); [void]$used.Add($c.HintKey) }
    foreach ($id in 'Dlls', 'AppleDriver') { [void]$used.Add("Diag.Check.$id") }
    # Ключи ошибок, которые возвращает Core:
    $coreText = (Get-ChildItem -LiteralPath (Join-Path $appRoot 'src/Core') -Filter '*.ps1' | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
    foreach ($m in [regex]::Matches($coreText, "'(Err\.[A-Za-z]+)'")) { [void]$used.Add($m.Groups[1].Value) }
    foreach ($m in [regex]::Matches($coreText, "'(Diag\.Hint\.[A-Za-z]+)'")) { [void]$used.Add($m.Groups[1].Value) }
    $missing = @($used | Where-Object { -not $ru.ContainsKey($_) } | Sort-Object)
    Assert-Equal 0 $missing.Count ("Missing keys: " + ($missing -join ', '))
}

Test 'Startup errors: problem detection, archive folders, messages (T-START)' {
    . (Join-Path $appRoot 'src/Startup.ps1')
    # Папка, куда можно писать, и куда нельзя (не существует); пробный файл не остаётся.
    $w = Join-Path $TestRoot 'writable'; [void][System.IO.Directory]::CreateDirectory($w)
    Assert-True (Test-DreddFolderWritable $w) 'Writable folder'
    Assert-Equal 0 @(Get-ChildItem -LiteralPath $w -Force).Count 'Probe file removed'
    Assert-False (Test-DreddFolderWritable (Join-Path $TestRoot 'no\such\folder')) 'Missing folder is not writable'

    # Распаковка «на минутку»: проводник, WinRAR, 7-Zip. Обычная папка и папка в TEMP без признаков архива — нет.
    $tmp = 'C:\Users\u\AppData\Local\Temp\'
    Assert-True (Test-DreddRunFromArchive "${tmp}Temp1_IPA_PILOTDREDD_4.7.1_portable.zip\IPA_PILOTDREDD_4.7.1" $tmp) 'Explorer zip'
    Assert-True (Test-DreddRunFromArchive "${tmp}Rar`$EXa1234.5678\IPA_PILOTDREDD" $tmp) 'WinRAR'
    Assert-True (Test-DreddRunFromArchive "${tmp}7zO8A1B2C3D" $tmp) '7-Zip'
    Assert-False (Test-DreddRunFromArchive 'C:\Users\u\Desktop\IPA_PILOTDREDD_4.7.1' $tmp) 'Desktop'
    Assert-False (Test-DreddRunFromArchive "${tmp}IPADredd\abc" $tmp) 'Own temp folder'

    # Отказ в доступе → ReadOnlyFolder, только если папка программы правда только для чтения.
    $denied = New-Object System.Management.Automation.MethodInvocationException ('Exception calling "CreateDirectory"', (New-Object System.UnauthorizedAccessException "Access to the path 'C:\Users\X\Logs' is denied."))
    Assert-Equal 'ReadOnlyFolder' (Get-DreddStartupProblem -Exception $denied -FolderWritable $false) 'Denied + read-only'
    Assert-Equal 'Unknown' (Get-DreddStartupProblem -Exception $denied -FolderWritable $true) 'Denied elsewhere'
    # XamlReader::Parse → MethodInvocationException с XamlParseException внутри (случай «неизвестный член TextBox.IsReadOnly»).
    Add-Type -AssemblyName PresentationFramework
    $xaml = New-Object System.Management.Automation.MethodInvocationException ('Exception calling "Parse"', (New-Object System.Windows.Markup.XamlParseException "Cannot set unknown member 'System.Windows.Controls.TextBox.IsReadOnly'."))
    Assert-Equal 'BrokenDotNet' (Get-DreddStartupProblem -Exception $xaml) 'XAML'
    Assert-Equal 'Unknown' (Get-DreddStartupProblem -Exception (New-Object System.IO.FileNotFoundException 'x')) 'Other'

    # Тексты: версия, путь, FAQ, сырой текст обрезан; у предупреждения об архиве нет вопроса про FAQ.
    $m = Get-DreddStartupMessage -Problem ReadOnlyFolder -Raw ('e' * 2000) -Version '4.7.1' -AppRoot 'C:\Users\App' -Language ru
    Assert-Match $m 'C:\\Users\\App' 'Path'
    Assert-Match $m 'Версия 4\.7\.1' 'Version'
    Assert-Match $m 'FAQ' 'FAQ'
    Assert-True ($m.Length -lt 1500) 'Raw text truncated'
    Assert-NotMatch (Get-DreddStartupMessage -Problem FromArchive -Version '4.7.1' -AppRoot 'x' -Language en) 'FAQ' 'Archive warning has no FAQ question'
    Assert-Match (Get-DreddStartupMessage -Problem BrokenDotNet -Version '' -Language en) 'Version \?' 'Unknown version'
    Assert-Equal 'ru' (Get-DreddStartupLanguage 'uk') 'uk → ru'
    Assert-Equal 'en' (Get-DreddStartupLanguage 'de') 'de → en'
    Assert-Match (Get-DreddFaqUrl -Section 'программа-не-запускается') '^https://github\.com/.+FAQ\.md#%D0%BF' 'FAQ anchor encoded'
}

# Уборка
Remove-Item -LiteralPath $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
$env:FAKE_STATE_DIR = $null; $env:FAKE_IPATOOL_HOME = $null
