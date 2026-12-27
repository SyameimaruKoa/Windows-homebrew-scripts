<#
.SYNOPSIS
    現在のWi-Fi接続情報を定期表示します。

.DESCRIPTION
    既定では netsh wlan show interfaces の全行をそのまま表示し、末尾に
    シグナルのバー、履歴（スパークライン）、最小・最大・平均を付けます。
    コンソールのサイズは変更しません。-Compact では SSID / BSSID / バンド /
    チャネル / 無線の種類 / Rx・Txレート / 認証・暗号 / シグナルだけを
    数行にまとめて表示します。
    Rssi が取れない環境では、シグナル%から換算した概算dBmを ~ 付きで表示します。
    終了は q / Esc / Ctrl+C です。

.PARAMETER Interval
    更新間隔（秒）を指定します。既定値は1秒です。
    1〜3600の整数を指定できます。

.PARAMETER Compact
    要点だけを数行にまとめて表示します。

.PARAMETER Raw
    既定表示と同じです（互換用）。netsh の全行をそのまま表示します。

.PARAMETER Once
    1回だけ表示して終了します。色や画面制御は使いません。

.PARAMETER Help
    このヘルプを表示します。

.EXAMPLE
    .\WiFi_Get-Info.ps1
    netsh の全行とシグナル履歴を更新表示します。

.EXAMPLE
    .\WiFi_Get-Info.ps1 -Interval 2
    2秒間隔で更新表示します。

.EXAMPLE
    .\WiFi_Get-Info.ps1 -Compact
    要点だけを数行で更新表示します。

.EXAMPLE
    .\WiFi_Get-Info.ps1 -Once
    現在のWi-Fi情報を1回だけ表示します。
#>

#region パラメータ
param(
    [Parameter(HelpMessage = "更新間隔を秒単位で指定します（デフォルト: 1）")]
    [ValidateRange(1, 3600)]
    [int]$Interval = 1,

    [Parameter(HelpMessage = "要点だけを数行にまとめて表示します。")]
    [switch]$Compact,

    [Parameter(HelpMessage = "既定表示と同じです（互換用）。")]
    [switch]$Raw,

    [Parameter(HelpMessage = "1回だけ表示して終了します。")]
    [switch]$Once,

    [Parameter(HelpMessage = "ヘルプを表示します。")]
    [Alias('h')]
    [switch]$Help
)
#endregion

# --help 指定にも対応
if ($args -contains '--help') {
    $Help = $true
}

if ($Help) {
    Get-Help $MyInvocation.MyCommand.Path -Full
    exit
}

$script:Esc = [string][char]27
$script:UseAnsi = $false
$script:History = @{}
$script:PreviousFrameLineCount = 0

function Enable-Ansi {
    if ($env:OS -ne 'Windows_NT') {
        return $true
    }
    try {
        if (-not ('WifiInfo.Native' -as [type])) {
            Add-Type -Namespace WifiInfo -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern System.IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll")] public static extern bool GetConsoleMode(System.IntPtr hConsoleHandle, out uint lpMode);
[DllImport("kernel32.dll")] public static extern bool SetConsoleMode(System.IntPtr hConsoleHandle, uint dwMode);
'@
        }
        $handle = [WifiInfo.Native]::GetStdHandle(-11)
        $mode = [uint32]0
        if (-not [WifiInfo.Native]::GetConsoleMode($handle, [ref]$mode)) {
            return $false
        }
        # ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004
        return [WifiInfo.Native]::SetConsoleMode($handle, $mode -bor 0x0004)
    }
    catch {
        return $false
    }
}

function Get-ContentWidth {
    param(
        [int]$MaxWidth = 110
    )

    $windowWidth = 80
    try {
        $windowWidth = [Console]::WindowWidth
    }
    catch {
        $windowWidth = 80
    }
    if ($windowWidth -lt 20) {
        $windowWidth = 80
    }
    # 広いコンソールでも間延びしないよう上限を付け、狭ければ追従する
    return [Math]::Max(40, [Math]::Min($MaxWidth, $windowWidth - 1))
}

function Get-DisplayWidth {
    param(
        [string]$Text
    )

    if ([string]::IsNullOrEmpty($Text)) {
        return 0
    }

    $width = 0
    $enumerator = [System.Globalization.StringInfo]::GetTextElementEnumerator($Text)
    while ($enumerator.MoveNext()) {
        $element = [string]$enumerator.Current
        $codePoint = [char]::ConvertToUtf32($element, 0)

        $isWide =
        ($codePoint -ge 0x1100 -and $codePoint -le 0x115F) -or
        ($codePoint -ge 0x2E80 -and $codePoint -le 0xA4CF) -or
        ($codePoint -ge 0xAC00 -and $codePoint -le 0xD7A3) -or
        ($codePoint -ge 0xF900 -and $codePoint -le 0xFAFF) -or
        ($codePoint -ge 0xFE10 -and $codePoint -le 0xFE6F) -or
        ($codePoint -ge 0xFF00 -and $codePoint -le 0xFF60) -or
        ($codePoint -ge 0xFFE0 -and $codePoint -le 0xFFE6)

        if ($isWide) {
            $width += 2
        }
        else {
            $width += 1
        }
    }

    return $width
}

function Format-LineForWidth {
    param(
        [string]$Text,
        [int]$MaxWidth
    )

    if ($null -eq $Text) {
        $Text = ''
    }

    if ($MaxWidth -lt 1) {
        return ''
    }

    $clean = $Text.TrimEnd("`r", "`n")
    $result = ''
    $currentWidth = 0

    $enumerator = [System.Globalization.StringInfo]::GetTextElementEnumerator($clean)
    while ($enumerator.MoveNext()) {
        $element = [string]$enumerator.Current
        $codePoint = [char]::ConvertToUtf32($element, 0)

        $charWidth = if (
            ($codePoint -ge 0x1100 -and $codePoint -le 0x115F) -or
            ($codePoint -ge 0x2E80 -and $codePoint -le 0xA4CF) -or
            ($codePoint -ge 0xAC00 -and $codePoint -le 0xD7A3) -or
            ($codePoint -ge 0xF900 -and $codePoint -le 0xFAFF) -or
            ($codePoint -ge 0xFE10 -and $codePoint -le 0xFE6F) -or
            ($codePoint -ge 0xFF00 -and $codePoint -le 0xFF60) -or
            ($codePoint -ge 0xFFE0 -and $codePoint -le 0xFFE6)
        ) { 2 } else { 1 }

        if (($currentWidth + $charWidth) -gt $MaxWidth) {
            break
        }

        $result += $element
        $currentWidth += $charWidth
    }

    if ($currentWidth -lt $MaxWidth) {
        $result += (' ' * ($MaxWidth - $currentWidth))
    }

    return $result
}

function Split-LineForWidth {
    param(
        [string]$Text,
        [int]$MaxWidth
    )

    $chunks = New-Object System.Collections.Generic.List[string]
    $rest = $Text
    while ((Get-DisplayWidth -Text $rest) -gt $MaxWidth) {
        $currentWidth = 0
        $cutIndex = 0
        $enumerator = [System.Globalization.StringInfo]::GetTextElementEnumerator($rest)
        while ($enumerator.MoveNext()) {
            $element = [string]$enumerator.Current
            $elementWidth = Get-DisplayWidth -Text $element
            if (($currentWidth + $elementWidth) -gt $MaxWidth) {
                break
            }
            $currentWidth += $elementWidth
            $cutIndex += $element.Length
        }
        if ($cutIndex -lt 1) {
            break
        }
        # 空白で折り返せるなら、MACアドレス等の途中で切らない
        $spaceIndex = $rest.LastIndexOf(' ', $cutIndex - 1)
        if ($spaceIndex -gt ($MaxWidth / 2)) {
            $cutIndex = $spaceIndex
        }
        $chunks.Add($rest.Substring(0, $cutIndex))
        $rest = '  ' + $rest.Substring($cutIndex).TrimStart()
    }
    $chunks.Add($rest)
    return $chunks
}

function Get-WifiLines {
    if ($env:OS -eq 'Windows_NT') {
        # netshをUTF-8コードページ経由で実行して文字化けを回避
        $lines = cmd /d /c "chcp 65001>nul & netsh wlan show interfaces" 2>&1
    }
    else {
        $lines = netsh wlan show interfaces 2>&1
    }
    return @($lines | ForEach-Object { [string]$_ })
}

function ConvertFrom-NetshInterfaces {
    param(
        [string[]]$Lines
    )

    # 日本語 / 英語ラベルを同じキーへ寄せる
    $labelMap = @{
        '名前'                 = 'Name'
        'Name'                 = 'Name'
        '状態'                 = 'State'
        'State'                = 'State'
        'SSID'                 = 'SSID'
        'BSSID'                = 'BSSID'
        'AP BSSID'             = 'BSSID'
        'MLD AP BSSID'         = 'MldBssid'
        '無線の種類'           = 'Radio'
        'Radio type'           = 'Radio'
        '認証'                 = 'Auth'
        'Authentication'       = 'Auth'
        '暗号'                 = 'Cipher'
        'Cipher'               = 'Cipher'
        'バンド'               = 'Band'
        'Band'                 = 'Band'
        'チャネル'             = 'Channel'
        'Channel'              = 'Channel'
        '受信速度 (Mbps)'      = 'RxRate'
        'Receive rate (Mbps)'  = 'RxRate'
        '送信速度 (Mbps)'      = 'TxRate'
        'Transmit rate (Mbps)' = 'TxRate'
        'シグナル'             = 'Signal'
        'Signal'               = 'Signal'
        'Rssi'                 = 'Rssi'
        'プロファイル'         = 'Profile'
        'Profile'              = 'Profile'
    }

    $interfaces = New-Object System.Collections.Generic.List[hashtable]
    $current = $null

    foreach ($line in $Lines) {
        if ($line -notmatch '^\s*(.+?)\s*:\s?(.*)$') {
            continue
        }
        $label = $Matches[1].Trim()
        $value = $Matches[2].Trim()
        if (-not $labelMap.ContainsKey($label)) {
            continue
        }
        $key = $labelMap[$label]

        if ($key -eq 'Name') {
            $current = @{}
            $interfaces.Add($current)
        }
        if ($null -eq $current) {
            $current = @{}
            $interfaces.Add($current)
        }
        $current[$key] = $value
    }

    return $interfaces
}

function New-FrameLine {
    param(
        [string]$Text,
        [string]$Color = ''
    )
    return @{ Text = $Text; Color = $Color }
}

function Get-SignalColor {
    param(
        [int]$Signal
    )
    if ($Signal -ge 70) {
        return '32'
    }
    if ($Signal -ge 50) {
        return '33'
    }
    return '31'
}

function Format-InterfaceBlock {
    param(
        [hashtable]$Interface,
        [int]$Width
    )

    $lines = New-Object System.Collections.Generic.List[hashtable]

    $name = $Interface['Name']
    if ([string]::IsNullOrEmpty($name)) {
        $name = 'Wi-Fi'
    }
    $state = $Interface['State']
    $ssid = $Interface['SSID']
    $connected = (-not [string]::IsNullOrEmpty($ssid)) -or ($state -eq '接続済み') -or ($state -eq 'connected')

    if (-not $connected) {
        $lines.Add((New-FrameLine -Text "[$name] $state" -Color '33'))
        return $lines
    }

    if ([string]::IsNullOrEmpty($ssid)) {
        $ssid = '(hidden)'
    }
    $lines.Add((New-FrameLine -Text "SSID   $ssid" -Color '1'))

    $bssidParts = @()
    if (-not [string]::IsNullOrEmpty($Interface['BSSID'])) {
        $bssidParts += $Interface['BSSID']
    }
    if (-not [string]::IsNullOrEmpty($Interface['Band'])) {
        $bssidParts += $Interface['Band']
    }
    if (-not [string]::IsNullOrEmpty($Interface['Channel'])) {
        $bssidParts += "ch $($Interface['Channel'])"
    }
    if (-not [string]::IsNullOrEmpty($Interface['Radio'])) {
        $bssidParts += $Interface['Radio']
    }
    if ($bssidParts.Count -gt 0) {
        $lines.Add((New-FrameLine -Text "BSSID  $($bssidParts -join '  ')"))
    }

    if (-not [string]::IsNullOrEmpty($Interface['MldBssid'])) {
        $linkMatches = [regex]::Matches($Interface['MldBssid'], 'LinkID:\s*(\d+).*?AP:\s*([0-9A-Fa-f:]{17}).*?RSSI:\s*(-?\d+).*?Channel:\s*(\d+).*?Band:\s*([0-9.]+ GHz).*?BW:\s*(\d+)')
        foreach ($linkMatch in $linkMatches) {
            $linkText = "Link$($linkMatch.Groups[1].Value)  $($linkMatch.Groups[5].Value) ch $($linkMatch.Groups[4].Value) BW $($linkMatch.Groups[6].Value)  RSSI $($linkMatch.Groups[3].Value)  AP $($linkMatch.Groups[2].Value)"
            $lines.Add((New-FrameLine -Text $linkText))
        }
    }

    $rateParts = @()
    if (-not [string]::IsNullOrEmpty($Interface['RxRate']) -or -not [string]::IsNullOrEmpty($Interface['TxRate'])) {
        $rateParts += "Rx $($Interface['RxRate']) / Tx $($Interface['TxRate']) Mbps"
    }
    $authParts = @()
    if (-not [string]::IsNullOrEmpty($Interface['Auth'])) {
        $authParts += $Interface['Auth']
    }
    if (-not [string]::IsNullOrEmpty($Interface['Cipher'])) {
        $authParts += $Interface['Cipher']
    }
    if ($authParts.Count -gt 0) {
        $rateParts += ($authParts -join ' / ')
    }
    if ($rateParts.Count -gt 0) {
        $lines.Add((New-FrameLine -Text "Rate   $($rateParts -join '   ')"))
    }

    foreach ($line in (Get-SignalLines -Interface $Interface -Name $name -Ssid $ssid -Width $Width)) {
        $lines.Add($line)
    }

    return $lines
}

function Get-SignalLines {
    param(
        [hashtable]$Interface,
        [string]$Name,
        [string]$Ssid,
        [int]$Width
    )

    $lines = New-Object System.Collections.Generic.List[hashtable]

    $signal = $null
    if ($Interface['Signal'] -match '(\d+)') {
        $signal = [int]$Matches[1]
    }
    if ($null -eq $signal) {
        return $lines
    }

    $historyKey = "$Name|$Ssid|$($Interface['BSSID'])"
    if (-not $script:History.ContainsKey($historyKey)) {
        $script:History[$historyKey] = New-Object System.Collections.Generic.List[int]
    }
    $history = $script:History[$historyKey]
    $history.Add($signal)
    while ($history.Count -gt 600) {
        $history.RemoveAt(0)
    }

    $stats = $history | Measure-Object -Minimum -Maximum -Average
    $barWidth = if ($Width -ge 60) { 20 } else { 10 }
    $filled = [int][Math]::Round($barWidth * $signal / 100)
    $bar = ('█' * $filled) + ('░' * ($barWidth - $filled))

    if (-not [string]::IsNullOrEmpty($Interface['Rssi'])) {
        $dbm = "$($Interface['Rssi']) dBm"
    }
    else {
        # Microsoftの対応付け: 0% = -100 dBm, 100% = -50 dBm
        $dbm = "~$([int][Math]::Round(-100 + $signal / 2)) dBm"
    }

    if ($Width -ge 60) {
        $signalText = "Signal $bar $signal% ($dbm)  min $($stats.Minimum) max $($stats.Maximum) avg $([Math]::Round($stats.Average, 1))"
    }
    else {
        $signalText = "Signal $bar $signal% ($dbm)  min$($stats.Minimum) max$($stats.Maximum)"
    }
    $lines.Add((New-FrameLine -Text $signalText -Color (Get-SignalColor -Signal $signal)))

    $blocks = @('▁', '▂', '▃', '▄', '▅', '▆', '▇', '█')
    $histWidth = [Math]::Max(10, $Width - 7)
    $start = [Math]::Max(0, $history.Count - $histWidth)
    $spark = ''
    for ($i = $start; $i -lt $history.Count; $i++) {
        $level = [int][Math]::Floor($history[$i] / 100 * 7.99)
        $spark += $blocks[$level]
    }
    $lines.Add((New-FrameLine -Text "Hist   $spark" -Color '90'))

    return $lines
}

function Get-Frame {
    param(
        [int]$Width
    )

    $wifiLines = Get-WifiLines
    $timestamp = Get-Date -Format 'HH:mm:ss'
    $frame = New-Object System.Collections.Generic.List[hashtable]

    if (-not $Compact) {
        $frame.Add((New-FrameLine -Text "Wi-Fi $timestamp  every ${Interval}s  [q] quit" -Color '36'))
        foreach ($line in $wifiLines) {
            if ([string]::IsNullOrWhiteSpace($line)) {
                continue
            }
            # 共通の字下げだけ外し、中身と相対的な字下げはそのまま残す
            $text = $line.TrimEnd()
            if ($text.StartsWith('    ')) {
                $text = $text.Substring(4)
            }
            foreach ($chunk in (Split-LineForWidth -Text $text -MaxWidth $Width)) {
                $frame.Add((New-FrameLine -Text $chunk))
            }
        }
        $interfaces = ConvertFrom-NetshInterfaces -Lines $wifiLines
        foreach ($interface in $interfaces) {
            if ($interface['Signal'] -match '\d+') {
                $name = $interface['Name']
                if ([string]::IsNullOrEmpty($name)) {
                    $name = 'Wi-Fi'
                }
                foreach ($line in (Get-SignalLines -Interface $interface -Name $name -Ssid $interface['SSID'] -Width $Width)) {
                    $frame.Add($line)
                }
                break
            }
        }
        return $frame
    }

    $frame.Add((New-FrameLine -Text "Wi-Fi $timestamp  every ${Interval}s  [q] quit" -Color '36'))

    $interfaces = ConvertFrom-NetshInterfaces -Lines $wifiLines
    if ($interfaces.Count -eq 0) {
        foreach ($line in $wifiLines) {
            if (-not [string]::IsNullOrWhiteSpace($line)) {
                $frame.Add((New-FrameLine -Text $line.Trim()))
            }
        }
        if ($frame.Count -eq 1) {
            $frame.Add((New-FrameLine -Text 'Wi-Fi interface not found' -Color '33'))
        }
        return $frame
    }

    $first = $true
    foreach ($interface in $interfaces) {
        if (-not $first) {
            $frame.Add((New-FrameLine -Text ''))
        }
        $first = $false
        foreach ($line in (Format-InterfaceBlock -Interface $interface -Width $Width)) {
            $frame.Add($line)
        }
    }

    return $frame
}

function Write-Frame {
    param(
        [System.Collections.Generic.List[hashtable]]$Frame,
        [int]$Width
    )

    $rendered = New-Object System.Collections.Generic.List[string]
    foreach ($line in $Frame) {
        $padded = Format-LineForWidth -Text $line.Text -MaxWidth $Width
        if ($script:UseAnsi -and -not [string]::IsNullOrEmpty($line.Color)) {
            $rendered.Add("$($script:Esc)[$($line.Color)m$padded$($script:Esc)[0m")
        }
        else {
            $rendered.Add($padded)
        }
    }

    # 前回より行数が減った分は空白行で消す
    for ($i = $Frame.Count; $i -lt $script:PreviousFrameLineCount; $i++) {
        $rendered.Add(' ' * $Width)
    }
    $script:PreviousFrameLineCount = $Frame.Count

    if ($script:UseAnsi) {
        [Console]::Write("$($script:Esc)[H")
    }
    else {
        try {
            $Host.UI.RawUI.CursorPosition = New-Object System.Management.Automation.Host.Coordinates(0, 0)
        }
        catch {
        }
    }
    [Console]::Write(($rendered -join [Environment]::NewLine))
}

function Test-QuitKey {
    if ([Console]::IsInputRedirected) {
        return $false
    }
    try {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq 'Q' -or $key.Key -eq 'Escape') {
                return $true
            }
            if ($key.Key -eq 'C' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                return $true
            }
        }
    }
    catch {
        return $false
    }
    return $false
}

$script:MaxContentWidth = if ($Compact) { 72 } else { 110 }

$previousOutputEncoding = $null
try {
    $previousOutputEncoding = [Console]::OutputEncoding
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
}
catch {
}

if ($Once) {
    try {
        $width = Get-ContentWidth -MaxWidth $script:MaxContentWidth
        foreach ($line in (Get-Frame -Width $width)) {
            Write-Host $line.Text
        }
    }
    finally {
        try {
            if ($null -ne $previousOutputEncoding) {
                [Console]::OutputEncoding = $previousOutputEncoding
            }
        }
        catch {
        }
    }
    exit
}

$script:UseAnsi = Enable-Ansi
$previousTreatControlC = $false
try {
    if (-not [Console]::IsInputRedirected) {
        $previousTreatControlC = [Console]::TreatControlCAsInput
        [Console]::TreatControlCAsInput = $true
    }
}
catch {
}

try {
    if ($script:UseAnsi) {
        [Console]::Write("$($script:Esc)[2J$($script:Esc)[H$($script:Esc)[?25l")
    }
    else {
        Clear-Host
    }

    while ($true) {
        $width = Get-ContentWidth -MaxWidth $script:MaxContentWidth
        Write-Frame -Frame (Get-Frame -Width $width) -Width $width

        $deadline = (Get-Date).AddSeconds($Interval)
        $quit = $false
        while ((Get-Date) -lt $deadline) {
            if (Test-QuitKey) {
                $quit = $true
                break
            }
            Start-Sleep -Milliseconds 50
        }
        if ($quit) {
            break
        }
    }
}
finally {
    if ($script:UseAnsi) {
        [Console]::Write("$($script:Esc)[?25h")
    }
    try {
        if (-not [Console]::IsInputRedirected) {
            [Console]::TreatControlCAsInput = $previousTreatControlC
        }
    }
    catch {
    }
    try {
        if ($null -ne $previousOutputEncoding) {
            [Console]::OutputEncoding = $previousOutputEncoding
        }
    }
    catch {
    }
    Write-Host ''
}
