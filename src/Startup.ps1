# Понятные ошибки запуска (4.7.1, T-START).
# Подключается первым в IPA_Dredd.ps1, до ядра и WPF: ничего, кроме .NET и Windows Forms, не требует —
# ошибка может случиться, когда ядро ещё не загружено или WPF на компьютере повреждён.

$script:DreddFaqBaseUrl = 'https://github.com/PiloTDredd/IPA_PILOTDREDD/blob/main/docs/FAQ.md'

function Get-DreddFaqUrl {
    # Ссылка на FAQ; -Section — якорь заголовка на GitHub (кириллица кодируется).
    param([string]$Section)
    if (-not $Section) { return $script:DreddFaqBaseUrl }
    return $script:DreddFaqBaseUrl + '#' + [Uri]::EscapeDataString($Section)
}

function Get-DreddStartupLanguage {
    # Настройки ещё не прочитаны — язык по системе: русский для ru/uk/be/kk, иначе английский.
    param([string]$Culture = [System.Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName)
    if ($Culture -in 'ru', 'uk', 'be', 'kk') { return 'ru' }
    return 'en'
}

function Test-DreddFolderWritable {
    # Можно ли создать и удалить файл в папке (C:\Program Files, корень C:\Users и т. п. — нельзя).
    param([string]$Path)
    $probe = Join-Path $Path ('.write-test-{0}.tmp' -f [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($probe, 'ok')
        [System.IO.File]::Delete($probe)
        return $true
    } catch {
        return $false
    }
}

function Test-DreddRunFromArchive {
    # Папка программы — временная папка, куда проводник, WinRAR или 7-Zip распаковали архив «на минутку»:
    # настройки, журналы и скачанные IPA пропадут, когда архиватор её удалит.
    param([string]$Path, [string]$TempPath = [System.IO.Path]::GetTempPath())
    if (-not $Path -or -not $TempPath) { return $false }
    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\') + '\'
    $temp = [System.IO.Path]::GetFullPath($TempPath).TrimEnd('\') + '\'
    if (-not $full.StartsWith($temp, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    $rest = $full.Substring($temp.Length)
    return [bool]($rest -match '^(Temp\d+_[^\\]*\.zip|Rar\$[^\\]+|7z[A-Za-z0-9]+)\\')
}

function Get-DreddExceptionChain {
    param($Exception)
    $list = @()
    $e = $Exception
    while ($null -ne $e -and $list.Count -lt 10) { $list += $e; $e = $e.InnerException }
    return $list
}

function Get-DreddStartupProblem {
    # Что за ошибка запуска: ReadOnlyFolder (нельзя писать в папку программы), BrokenDotNet (не загрузился XAML окна —
    # .NET/WPF повреждён или урезан), Unknown. -FolderWritable передаётся снаружи, чтобы функцию можно было проверить тестом.
    param($Exception, [bool]$FolderWritable = $true)
    $chain = @(Get-DreddExceptionChain $Exception)
    $types = @($chain | ForEach-Object { $_.GetType().FullName })
    $text = ($chain | ForEach-Object { $_.Message }) -join "`n"
    $denied = ($types -contains 'System.UnauthorizedAccessException') -or ($text -match 'Отказано в доступе|Access to the path .* is denied')
    if ($denied -and -not $FolderWritable) { return 'ReadOnlyFolder' }
    if (($types | Where-Object { $_ -match 'Xaml' }) -or ($text -match 'XamlReader|XamlParse|Xaml')) { return 'BrokenDotNet' }
    return 'Unknown'
}

function Get-DreddStartupMessage {
    # Текст окна ошибки запуска. Сырой текст ошибки остаётся внизу (для Issues), но короче 700 знаков.
    param(
        [ValidateSet('ReadOnlyFolder', 'BrokenDotNet', 'FromArchive', 'Unknown')][string]$Problem,
        [string]$Raw,
        [string]$Version,
        [string]$AppRoot,
        [ValidateSet('ru', 'en')][string]$Language = 'ru'
    )
    if ($Raw -and $Raw.Length -gt 700) { $Raw = $Raw.Substring(0, 700) + '…' }
    $ver = if ($Version) { $Version } else { '?' }
    if ($Language -eq 'ru') {
        $head = switch ($Problem) {
            'ReadOnlyFolder' { "Программа не может записывать в свою папку:`n$AppRoot`n`nWindows не даёт писать в C:\Program Files, C:\Windows и прямо в C:\Users. Перенесите папку программы целиком на Рабочий стол, в Документы или на флешку и запустите снова." }
            'BrokenDotNet' { "Не удалось открыть окно программы: похоже, на компьютере повреждён или урезан .NET Framework (так бывает на «облегчённых» сборках Windows).`n`nЧто сделать: установите .NET Framework 4.8 и запустите .NET Framework Repair Tool от Microsoft. Ссылки и другие способы — в FAQ." }
            'FromArchive' { "Похоже, программа запущена прямо из архива — из временной папки:`n$AppRoot`n`nНастройки, вход и скачанные IPA пропадут, когда архиватор удалит эту папку. Распакуйте архив целиком на Рабочий стол или в Документы и запускайте оттуда." }
            default { 'IPA PILOTDREDD не удалось запустить.' }
        }
        $tail = "`n`nВерсия $ver. Ctrl+C — скопировать этот текст."
        if ($Problem -ne 'FromArchive') { $tail += "`nОткрыть страницу с решениями (FAQ)?" }
        $rawLabel = 'Текст ошибки:'
    } else {
        $head = switch ($Problem) {
            'ReadOnlyFolder' { "The app cannot write to its folder:`n$AppRoot`n`nWindows does not allow writing to C:\Program Files, C:\Windows or directly to C:\Users. Move the whole app folder to the Desktop, Documents or a USB drive and start it again." }
            'BrokenDotNet' { "Could not open the app window: .NET Framework on this PC looks damaged or stripped down (common on `"lite`" Windows builds).`n`nWhat to do: install .NET Framework 4.8 and run the Microsoft .NET Framework Repair Tool. Links and more steps are in the FAQ." }
            'FromArchive' { "It looks like the app was started directly from the archive, from a temporary folder:`n$AppRoot`n`nSettings, sign-in and downloaded IPAs will be lost when the archiver deletes this folder. Extract the whole archive to the Desktop or Documents and start it from there." }
            default { 'IPA PILOTDREDD could not start.' }
        }
        $tail = "`n`nVersion $ver. Ctrl+C copies this text."
        if ($Problem -ne 'FromArchive') { $tail += "`nOpen the troubleshooting page (FAQ)?" }
        $rawLabel = 'Error:'
    }
    $body = $head
    if ($Raw -and $Problem -ne 'FromArchive') { $body += "`n`n$rawLabel`n$Raw" }
    return $body + $tail
}

function Get-DreddStartupVersion {
    param([string]$AppRoot)
    try {
        $v = [System.IO.File]::ReadAllText((Join-Path $AppRoot 'VERSION')).Trim()
        if ($v -match '^\d+\.\d+\.\d+$') { return $v }
    } catch { }
    return ''
}

function Show-DreddStartupError {
    # Окно Windows Forms, а не WPF: WPF может быть как раз тем, что сломано. «Да» открывает FAQ.
    param([string]$Problem, [string]$Raw, [string]$AppRoot)
    $lang = Get-DreddStartupLanguage
    $text = Get-DreddStartupMessage -Problem $Problem -Raw $Raw -Version (Get-DreddStartupVersion $AppRoot) -AppRoot $AppRoot -Language $lang
    Add-Type -AssemblyName System.Windows.Forms
    $answer = [System.Windows.Forms.MessageBox]::Show($text, 'IPA PILOTDREDD', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Error)
    if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
        try { Start-Process (Get-DreddFaqUrl -Section 'программа-не-запускается') } catch { }
    }
}

function Show-DreddArchiveWarning {
    param([string]$AppRoot)
    $lang = Get-DreddStartupLanguage
    $text = Get-DreddStartupMessage -Problem FromArchive -Version (Get-DreddStartupVersion $AppRoot) -AppRoot $AppRoot -Language $lang
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show($text, 'IPA PILOTDREDD', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
}
