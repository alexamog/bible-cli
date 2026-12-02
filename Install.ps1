<#
.SYNOPSIS
    One-time setup for the Bible Verse Lookup Tool.

.DESCRIPTION
    1. Dot-sources this repo's BibleVerseTool.ps1 directly from where you cloned
       it, so the "verse", "bible", and "savedverses" commands are available in
       every new PowerShell window. No copy is made - "git pull" updates the
       live tool. Safe to re-run; it will not add the line twice.
    2. Writes that line to BOTH the Windows PowerShell 5.1 and PowerShell 7
       profiles, so it works whichever one you open.
    3. Asks where the Bible text should come from and saves it in your
       personal settings file (%USERPROFILE%\.lsm-verse.json):
         - the Recovery Version EPUB (offline, with footnotes, no account):
           drag the .epub file, or the folder it's in, into the window
         - the LSM API (api.lsm.org): enter your appid and token
       Re-run it any time to switch.

.PARAMETER Source
    Skip the question: "Epub" or "Api".

.PARAMETER EpubPath
    The EPUB file (or a folder containing it). Implies -Source Epub.

.PARAMETER AppId
    Your api.lsm.org appid (with -Source Api).

.PARAMETER Token
    Your api.lsm.org token (with -Source Api).

.EXAMPLE
    .\Install.ps1

.EXAMPLE
    .\Install.ps1 -EpubPath "$HOME\Downloads\HolyBible.epub"

.EXAMPLE
    .\Install.ps1 -Source Api -AppId myapp -Token mytoken

.NOTES
    If PowerShell refuses to run this ("running scripts is disabled"), start it
    with:
        powershell -ExecutionPolicy Bypass -File .\Install.ps1
    and enable local scripts for future sessions:
        Set-ExecutionPolicy -Scope CurrentUser RemoteSigned

    Your appid/token go in %USERPROFILE%\.lsm-verse.json - NEVER in the tracked
    .lsm-verse.example.json (that one is committed to git).
#>

param(
    [ValidateSet('', 'Epub', 'Api')]
    [string]$Source   = '',
    [string]$EpubPath = '',
    [string]$AppId    = '',
    [string]$Token    = ''
)

$here       = $PSScriptRoot
$toolSource = Join-Path $here "BibleVerseTool.ps1"

if (-not (Test-Path $toolSource)) {
    Write-Host "Cannot find BibleVerseTool.ps1 next to this installer ($toolSource)." -ForegroundColor Red
    Write-Host "Run Install.ps1 from inside the cloned repo folder." -ForegroundColor Yellow
    return
}

# Files cloned/downloaded can carry a Mark-of-the-Web that blocks them under
# RemoteSigned. Clear it so the profile can dot-source the tool.
try { Unblock-File -Path $toolSource -ErrorAction Stop } catch { }

# The line the profile will run. Absolute path to the tool in this repo, so it
# does not matter where the profile lives or which PowerShell edition loads it.
$dotSourceLine = ". `"$toolSource`""

# Figure out both profile locations (5.1 = WindowsPowerShell, 7 = PowerShell).
# Derive the Documents folder from the running host's own $PROFILE so OneDrive
# folder redirection is handled correctly.
$psDir = Split-Path $PROFILE -Parent
$docs  = Split-Path $psDir  -Parent
$targets = @(
    (Join-Path $docs 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1'),
    (Join-Path $docs 'PowerShell\Microsoft.PowerShell_profile.ps1')
) | Select-Object -Unique

foreach ($profilePath in $targets) {
    $profileDir = Split-Path $profilePath -Parent
    if (-not (Test-Path $profileDir)) {
        New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
    }
    if (-not (Test-Path $profilePath)) {
        New-Item -ItemType File -Path $profilePath | Out-Null
    }

    $profileText = Get-Content $profilePath -Raw -ErrorAction SilentlyContinue
    if ($profileText -and $profileText -match [regex]::Escape("BibleVerseTool.ps1")) {
        Write-Host "Profile already loads the tool - left untouched: $profilePath" -ForegroundColor Yellow
        continue
    }

    try {
        Add-Content -Path $profilePath -Value "`n# Bible Verse Lookup Tool`nClear-Host`n$dotSourceLine`n" -Encoding utf8 -ErrorAction Stop
    } catch {
        Write-Host "Could not write to $profilePath : $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "Add this line to it yourself:  $dotSourceLine" -ForegroundColor Yellow
        continue
    }

    # Verify the line actually landed (OneDrive sync or a lock can silently
    # eat the write - the original bug this installer had).
    $verifyText = Get-Content $profilePath -Raw -ErrorAction SilentlyContinue
    if ($verifyText -and $verifyText -match [regex]::Escape("BibleVerseTool.ps1")) {
        Write-Host "Added tool to profile: $profilePath" -ForegroundColor Green
    } else {
        Write-Host "Wrote to $profilePath but the line is not there afterwards - something (maybe OneDrive sync) blocked it." -ForegroundColor Red
        Write-Host "Open it yourself and add:  $dotSourceLine" -ForegroundColor Yellow
    }
}

# ------------------------------------------------------------
# Where the Bible text comes from: the EPUB or the API
# ------------------------------------------------------------
$credPath = Join-Path $HOME ".lsm-verse.json"

function Read-BibleSettings {
    $settings = [ordered]@{ appid = "YOUR_APPID"; token = "YOUR_TOKEN"; epub = "" }
    if (Test-Path $credPath) {
        try {
            $existing = Get-Content $credPath -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($existing) { foreach ($p in $existing.PSObject.Properties) { $settings[$p.Name] = $p.Value } }
        } catch {
            Write-Host "$credPath isn't valid JSON - it will be rewritten (a backup is kept)." -ForegroundColor Yellow
            Copy-Item $credPath "$credPath.bak" -Force
        }
    }
    return $settings
}

function Save-BibleSettings($settings) {
    $settings | ConvertTo-Json | Set-Content -Path $credPath -Encoding utf8
}

function Test-ApiCredential($settings) {
    return [bool]($settings.appid -and $settings.token -and
                  "$($settings.appid)" -notlike "YOUR_*" -and "$($settings.token)" -notlike "YOUR_*")
}

function Get-EpubChapterCount([string]$path) {
    # The Recovery Version EPUB keeps one file per chapter, e.g. OEBPS/43_John_3.htm
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($path)
        try { return @($zip.Entries | Where-Object { $_.FullName -match '\d{2}_[^_/]+_\d+\.htm$' }).Count }
        finally { $zip.Dispose() }
    } catch { return 0 }
}

function Resolve-EpubInput([string]$raw) {
    # Accepts what a drag-and-drop or a typed path gives: quoted or not, a
    # leading "& " (PowerShell's drop format), a file:/// URL, or a folder.
    $p = "$raw".Trim()
    if ($p.StartsWith('& ')) { $p = $p.Substring(2).Trim() }
    $p = $p.Trim('"', "'", ' ')
    if ($p -match '^file:///') { $p = [Uri]::UnescapeDataString(($p -replace '^file:///', '')) }
    if (-not $p) { return $null }
    $p = [Environment]::ExpandEnvironmentVariables($p)
    if (-not (Test-Path -LiteralPath $p)) {
        Write-Host "  Nothing found at: $p" -ForegroundColor Yellow
        return $null
    }
    $item = Get-Item -LiteralPath $p
    if ($item.PSIsContainer) {
        $found = @(Get-ChildItem -LiteralPath $item.FullName -Filter *.epub -File -ErrorAction SilentlyContinue)
        if (-not $found) { $found = @(Get-ChildItem -LiteralPath $item.FullName -Filter *.epub -File -Recurse -Depth 2 -ErrorAction SilentlyContinue) }
        if (-not $found) {
            Write-Host "  No .epub file in $($item.FullName)" -ForegroundColor Yellow
            return $null
        }
        # Only the Recovery Version Bible has a file per chapter; skip hymnals, ministry books, Life-Studies.
        $bibles = @($found | Where-Object { (Get-EpubChapterCount $_.FullName) -ge 1000 })
        if ($bibles.Count -ge 1) { $found = $bibles }
        if ($found.Count -eq 1) { return $found[0].FullName }
        Write-Host "  Several EPUBs in that folder:"
        for ($i = 0; $i -lt $found.Count; $i++) { Write-Host ("    {0}  {1}" -f ($i + 1), $found[$i].Name) }
        $pick = Read-Host "  Which one? (number)"
        if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $found.Count) { return $found[[int]$pick - 1].FullName }
        return $null
    }
    if ($item.Extension -ne '.epub') {
        Write-Host "  That's a $($item.Extension) file, not an .epub." -ForegroundColor Yellow
        return $null
    }
    return $item.FullName
}

function Set-EpubSource($settings, [string]$raw) {
    $path = Resolve-EpubInput $raw
    if (-not $path) { return $false }
    $count = Get-EpubChapterCount $path
    if ($count -lt 1000) {
        Write-Host "  $path doesn't look like the Recovery Version EPUB ($count chapter files found)." -ForegroundColor Yellow
        return $false
    }
    $settings['epub'] = $path
    Save-BibleSettings $settings
    Write-Host "  Reading from your EPUB ($count chapter files, with footnotes):" -ForegroundColor Green
    Write-Host "  $path" -ForegroundColor Green
    return $true
}

function Set-ApiSource($settings, [string]$id, [string]$tok) {
    $settings['epub'] = ""
    if ($id)  { $settings['appid'] = $id.Trim() }
    if ($tok) { $settings['token'] = $tok.Trim() }
    Save-BibleSettings $settings
    if (Test-ApiCredential $settings) {
        Write-Host "  Using api.lsm.org with your appid and token." -ForegroundColor Green
    } else {
        Write-Host "  Using api.lsm.org - but no appid/token yet." -ForegroundColor Yellow
        Write-Host "  Get them from https://api.lsm.org, then re-run Install.ps1 or edit $credPath" -ForegroundColor Yellow
    }
}

$settings = Read-BibleSettings
if ($EpubPath -and -not $Source) { $Source = 'Epub' }
$interactive = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected

Write-Host ""
if ($Source -eq 'Epub') {
    if (-not (Set-EpubSource $settings $EpubPath)) { Write-Host "EPUB not set. Re-run with a valid -EpubPath." -ForegroundColor Red }
} elseif ($Source -eq 'Api') {
    Set-ApiSource $settings $AppId $Token
} elseif (-not $interactive) {
    Save-BibleSettings $settings
    Write-Host "Settings file: $credPath (run Install.ps1 in a window to choose EPUB or API)." -ForegroundColor Yellow
} else {
    $current = $null
    if ($settings.epub -and (Test-Path -LiteralPath "$($settings.epub)")) { $current = "EPUB  ($($settings.epub))" }
    elseif (Test-ApiCredential $settings) { $current = "API  (appid $($settings.appid))" }

    Write-Host "Where should the Bible text come from?" -ForegroundColor Cyan
    Write-Host "  1  Recovery Version EPUB  - offline, with footnotes, no account needed"
    Write-Host "  2  LSM API (api.lsm.org)  - needs your own appid and token"
    if ($current) { Write-Host "     Enter = keep the current one: $current" -ForegroundColor DarkGray }
    do {
        $choice = "$(Read-Host 'Choose 1 or 2')".Trim()
    } until ($choice -in '1', '2' -or ($current -and $choice -eq ''))

    if ($choice -eq '1') {
        Write-Host ""
        Write-Host "Drag your .epub file (or the folder it's in) into this window, then press Enter." -ForegroundColor Cyan
        Write-Host "You can also type or paste the path. Leave it blank to skip." -ForegroundColor DarkGray
        $done = $false
        while (-not $done) {
            $raw = "$(Read-Host 'EPUB')"
            if (-not $raw.Trim()) {
                Write-Host "  Skipped. Run Set-BibleEpub `"<path>`" later, or re-run Install.ps1." -ForegroundColor Yellow
                Save-BibleSettings $settings
                break
            }
            $done = Set-EpubSource $settings $raw
            if (-not $done) { Write-Host "  Try again, or press Enter to skip." -ForegroundColor DarkGray }
        }
    } elseif ($choice -eq '2') {
        Write-Host ""
        Write-Host "Your appid and token from https://api.lsm.org (press Enter to keep what's there or fill in later)." -ForegroundColor Cyan
        $id  = Read-Host "appid"
        $sec = Read-Host "token (hidden)" -AsSecureString
        $tok = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
        Set-ApiSource $settings $id $tok
    } else {
        Save-BibleSettings $settings
        Write-Host "  Kept: $current" -ForegroundColor Green
    }
}

# The example file is tracked by git. If real credentials get typed into it by
# mistake instead of into $credPath, they are one "git push" away from being
# public - so say so loudly rather than letting it slide.
$examplePath = Join-Path $here ".lsm-verse.example.json"
try {
    $example = Get-Content $examplePath -Raw -ErrorAction Stop | ConvertFrom-Json
    if (($example.appid -and $example.appid -notlike "YOUR_*") -or
        ($example.token -and $example.token -notlike "YOUR_*")) {
        Write-Host ""
        Write-Host "WARNING: $examplePath appears to contain real credentials." -ForegroundColor Red
        Write-Host "That file is tracked by git - committing it would publish your token." -ForegroundColor Red
        Write-Host "Move them into $credPath and reset the example back to YOUR_APPID / YOUR_TOKEN." -ForegroundColor Yellow
    }
} catch {
    # Example file missing or unparseable - nothing to warn about.
}

Write-Host ""
Write-Host "Setup complete. Close and reopen PowerShell, then try:" -ForegroundColor Cyan
Write-Host "  verse John 3:16     bible John 3" -ForegroundColor Cyan
Write-Host "Switch sources any time: re-run Install.ps1 (or Set-BibleEpub `"<path>`" / Set-BibleEpub `"`")." -ForegroundColor DarkGray
