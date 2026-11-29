#requires -Version 5.1
<#
Archive-TV Programme Source Sanitizer v1.3.2
Offline-first bulk sanitizer with a language picker. No Archive.org requests or network metadata lookups.
- Default operation is preview only.
- Only confirmed commercials are moved.
- Uncertain entries remain in Programme Sources and are exported for review.
- Existing source files are backed up before any replacement.
- Programme source folder and Commercial destination folder are configurable and saved on D:.
- Confirmed commercials are appended to matching Commercial M3Us with URL-based duplicate removal.
- No Master Libraries, Profiles, Channel Playlists, Docker, or runtime files are touched.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$Root = 'D:\Archive-TV\Archive_TV_System'
$ProgrammeDir = Join-Path $Root 'archived_large_M3Us\programme-sources'
$CommercialDir = Join-Path $Root 'archived_large_M3Us\commercial-sources'
$UncertainDir = Join-Path $Root 'archived_large_M3Us\uncertain-review'
$SettingsDir = Join-Path $Root 'system\programme-source-sanitizer'
$SettingsPath = Join-Path $SettingsDir 'sanitizer-settings.json'
$CheckpointDir = Join-Path $Root 'archived_large_M3Us\checkpoints'
$BackupDir = Join-Path $Root 'backups\programme-source-sanitizer'
$ReportDir = Join-Path $Root 'logs\programme-source-sanitizer'
$CachePath = Join-Path $CheckpointDir 'sanitizer-metadata-cache.json'

function Write-Colour {
    param([string]$Text, [ConsoleColor]$Color = [ConsoleColor]::White)
    Write-Host $Text -ForegroundColor $Color
}
function Pause-Menu {
    [void](Read-Host 'Press Enter to continue')
}
function Ensure-Directories {
    foreach ($p in @($SettingsDir,$CheckpointDir,$BackupDir,$ReportDir,$UncertainDir)) {
        if (-not (Test-Path -LiteralPath $p)) {
            New-Item -ItemType Directory -Path $p -Force | Out-Null
        }
    }
}
function Load-PathSettings {
    if (Test-Path -LiteralPath $SettingsPath) {
        try {
            $settings = Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
            if ($settings.ProgrammeSourceFolder -and ([string]$settings.ProgrammeSourceFolder -match '^[D d]:\\') -and (Test-Path -LiteralPath ([string]$settings.ProgrammeSourceFolder) -PathType Container)) {
                $script:ProgrammeDir = [IO.Path]::GetFullPath([string]$settings.ProgrammeSourceFolder)
            }
            if ($settings.CommercialDestinationFolder -and ([string]$settings.CommercialDestinationFolder -match '^D:\\')) {
                $script:CommercialDir = [IO.Path]::GetFullPath([string]$settings.CommercialDestinationFolder)
            }
            if ($settings.UncertainReviewFolder -and ([string]$settings.UncertainReviewFolder -match '^D:\\')) {
                $script:UncertainDir = [IO.Path]::GetFullPath([string]$settings.UncertainReviewFolder)
            }
        } catch {
            Write-Colour "Could not read saved path settings; using default paths. $($_.Exception.Message)" Yellow
        }
    }
}
function Save-PathSettings {
    if (-not (Test-Path -LiteralPath $SettingsDir)) { New-Item -ItemType Directory -Path $SettingsDir -Force | Out-Null }
    $settings = [pscustomobject]@{
        ProgrammeSourceFolder = $ProgrammeDir
        CommercialDestinationFolder = $CommercialDir
        UncertainReviewFolder = $UncertainDir
        Updated = (Get-Date).ToString('o')
    }
    $tmp = "$SettingsPath.tmp"
    $json = ConvertTo-Json -InputObject $settings -Depth 4
    [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $SettingsPath -Force
}
function Set-ProgrammeSourceFolder {
    Write-Host "Current Programme Source folder: $ProgrammeDir"
    $candidate = Read-Host 'Enter the full folder path containing Programme M3U files'
    if ([string]::IsNullOrWhiteSpace($candidate)) { return }
    $candidate = [Environment]::ExpandEnvironmentVariables($candidate.Trim().Trim('"'))
    $candidate = [IO.Path]::GetFullPath($candidate)
    if ($candidate -notmatch '^[D d]:\\') {
        Write-Colour 'Programme Source folders must be on D:. No setting was changed.' Red
        return
    }
    if ($candidate.TrimEnd([char]'\') -ieq $CommercialDir.TrimEnd([char]'\')) {
        Write-Colour 'The Programme Source folder cannot be the same folder as the Commercial destination.' Red
        return
    }
    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
        Write-Colour 'That folder does not exist. No setting was changed.' Red
        return
    }
    $found = @(Get-ChildItem -LiteralPath $candidate -Filter '*.m3u' -File -ErrorAction Stop)
    if ($found.Count -eq 0) {
        Write-Colour 'No .m3u files were found directly in that folder. No setting was changed.' Yellow
        return
    }
    $script:ProgrammeDir = [IO.Path]::GetFullPath($candidate)
    Save-PathSettings
    Write-Colour "Programme Source folder saved. Found $($found.Count) M3U file(s)." Green
}
function Set-CommercialDestinationFolder {
    Write-Host "Current Commercial destination folder: $CommercialDir"
    $candidate = Read-Host 'Enter the full folder path for extracted Commercial M3U files'
    if ([string]::IsNullOrWhiteSpace($candidate)) { return }
    $candidate = [Environment]::ExpandEnvironmentVariables($candidate.Trim().Trim('"'))
    $candidate = [IO.Path]::GetFullPath($candidate)
    if ($candidate -notmatch '^[D d]:\\') {
        Write-Colour 'Commercial output folders must be on D:. No setting was changed.' Red
        return
    }
    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
        $create = Read-Host 'Folder does not exist. Create it on D: now? [Y/N]'
        if ($create -notmatch '^(?i:y|yes)$') {
            Write-Colour 'Commercial destination was not changed.' Yellow
            return
        }
        New-Item -ItemType Directory -Path $candidate -Force -ErrorAction Stop | Out-Null
    }
    if ($candidate.TrimEnd([char]'\') -ieq $ProgrammeDir.TrimEnd([char]'\')) {
        Write-Colour 'The Commercial destination cannot be the same folder as the Programme Source folder.' Red
        return
    }
    $script:CommercialDir = $candidate
    Save-PathSettings
    Write-Colour 'Commercial destination folder saved.' Green
}

function Set-UncertainReviewFolder {
    Write-Host "Current Uncertain review folder: $UncertainDir"
    $candidate = Read-Host 'Enter the full folder path for uncertain review M3U exports'
    if ([string]::IsNullOrWhiteSpace($candidate)) { return }
    $candidate = [Environment]::ExpandEnvironmentVariables($candidate.Trim().Trim('"'))
    $candidate = [IO.Path]::GetFullPath($candidate)
    if ($candidate -notmatch '^D:\\') {
        Write-Colour 'Uncertain review folders must be on D:. No setting was changed.' Red
        return
    }
    if (-not (Test-Path -LiteralPath $candidate -PathType Container)) {
        $create = Read-Host 'Folder does not exist. Create it on D: now? [Y/N]'
        if ($create -notmatch '^(?i:y|yes)$') { return }
        New-Item -ItemType Directory -Path $candidate -Force -ErrorAction Stop | Out-Null
    }
    if ($candidate.TrimEnd([char]'\') -ieq $ProgrammeDir.TrimEnd([char]'\') -or
        $candidate.TrimEnd([char]'\') -ieq $CommercialDir.TrimEnd([char]'\')) {
        Write-Colour 'The Uncertain review folder must be separate from Programme and Commercial folders.' Red
        return
    }
    $script:UncertainDir = $candidate
    Save-PathSettings
    Write-Colour 'Uncertain review folder saved.' Green
}

function Get-ProgrammeFiles {
    if (-not (Test-Path -LiteralPath $ProgrammeDir -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $ProgrammeDir -Filter '*.m3u' -File | Sort-Object Name)
}
function Show-RegisteredPaths {
    Write-Host ''
    Write-Colour 'REGISTERED M3U FOLDERS' Cyan
    Write-Host "Programme Source folder    : $ProgrammeDir"
    Write-Host "Commercial destination     : $CommercialDir"
    Write-Host "Uncertain review folder    : $UncertainDir"
    Write-Host "Settings file              : $SettingsPath"
    $files = @(Get-ProgrammeFiles)
    Write-Host "Programme M3U files found  : $($files.Count)"
}

function Get-Cache {
    if (Test-Path -LiteralPath $CachePath) {
        try {
            $raw = Get-Content -LiteralPath $CachePath -Raw
            if ($raw.Trim()) {
                $parsed = $raw | ConvertFrom-Json
                $cache = @{}
                foreach ($property in $parsed.PSObject.Properties) {
                    $cache[$property.Name] = $property.Value
                }
                return $cache
            }
        } catch { }
    }
    return @{}
}
function Save-Cache($Cache) {
    $tmp = "$CachePath.tmp"
    $json = ConvertTo-Json -InputObject $Cache -Depth 8
    [System.IO.File]::WriteAllText($tmp, $json, [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $CachePath -Force
}
function Get-ArchiveIdentifier([string]$Url) {
    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }
    try {
        $u = [uri]$Url
        if ($u.Host -notmatch '(^|\.)archive\.org$') { return $null }
        $parts = @($u.AbsolutePath.Trim('/') -split '/')
        if ($parts.Count -ge 2 -and $parts[0] -in @('download','details','metadata')) {
            return [uri]::UnescapeDataString($parts[1])
        }
    } catch { }
    return $null
}
function Get-LocalMetadata {
    param([string]$Identifier, [hashtable]$Cache)
    if ([string]::IsNullOrWhiteSpace($Identifier)) { return $null }
    if ($Cache.ContainsKey($Identifier)) { return $Cache[$Identifier] }
    # Offline-only: no HTTP requests, no Archive.org API calls.
    return $null
}
function Get-EntryClassification {
    param(
        [string]$Extinf,
        [string]$Url,
        [object]$Metadata
    )

    # Separate the human-readable EXTINF title from attributes where possible.
    $titleText = $Extinf
    if ($Extinf -match '^\s*#EXTINF:[^,]*,(.*)$') {
        $titleText = $Matches[1]
    }
    $localText = "$titleText $Extinf $Url"
    $cachedText = ''
    if ($Metadata -and -not $Metadata.lookupFailed) {
        $cachedText = (@(
            $Metadata.title, $Metadata.description, $Metadata.creator,
            ($Metadata.subject -join ' '), ($Metadata.collection -join ' '),
            ($Metadata.files -join ' ')
        ) -join ' ')
    }

    $titleLower = $titleText.ToLowerInvariant()
    $all = ($localText + ' ' + $cachedText).ToLowerInvariant()

    # Strong, explicit commercial labels. Weak terms such as "trailer",
    # "promo", "sponsor", or "advert" alone are deliberately not sufficient.
    $strongTitle = '(?i)(^|[\s\[\(\-_:])(?:tv\s+)?commercial(?:s)?(?:$|[\s\]\)\-_:])|(^|[\s\[\(\-_:])advertisement(?:s)?(?:$|[\s\]\)\-_:])|(^|[\s\[\(\-_:])ad\s+spot(?:s)?(?:$|[\s\]\)\-_:])|(^|[\s\[\(\-_:])tv\s+spot(?:s)?(?:$|[\s\]\)\-_:])|public\s+service\s+announcement|(^|[\s\[\(\-_:])psa(?:$|[\s\]\)\-_:])'
    $strongMeta = '(?i)\b(commercials?|advertisements?|advertising|ad[\s_-]?spots?|tv[\s_-]?spots?|public[\s_-]?service[\s_-]?announcements?|psa\b|commercial[\s_-]?breaks?)\b'
    $programmeSignals = '(?i)\b(episode|season|feature[\s_-]?film|full[\s_-]?movie|television[\s_-]?series|sitcom|documentary|cartoon|animated[\s_-]?series)\b'
    $weakCommercial = '(?i)\b(trailer|preview|promo|promotion|sponsor|advert)\b'

    $titleCommercial = [regex]::IsMatch($titleText, $strongTitle)
    $metadataCommercial = [regex]::IsMatch($cachedText, $strongMeta)
    $programmeHits = [regex]::Matches($all, $programmeSignals).Count
    $weakHits = [regex]::Matches($all, $weakCommercial).Count

    if ($titleCommercial -and $programmeHits -eq 0) { return 'Commercial' }
    if ($metadataCommercial -and $programmeHits -eq 0) { return 'Commercial' }
    if ($metadataCommercial -and $programmeHits -le 1 -and
        [regex]::Matches($cachedText, $strongMeta).Count -ge 2) { return 'Commercial' }

    # Entries not confidently identified as commercials are never moved.
    if ($programmeHits -gt 0 -and -not $titleCommercial -and -not $metadataCommercial -and $weakHits -eq 0) {
        return 'Programme'
    }
    return 'Review'
}
function Read-M3U {
    param([string]$Path)
    $lines = [System.IO.File]::ReadAllLines($Path)
    $header = '#EXTM3U'
    $entries = New-Object System.Collections.Generic.List[object]
    $pending = New-Object System.Collections.Generic.List[string]
    foreach ($line in $lines) {
        if ($line -match '^\s*#EXTM3U') { $header = $line; continue }
        if ($line -match '^\s*$') { continue }
        if ($line.StartsWith('#')) {
            $pending.Add($line)
            continue
        }
        $extinf = ''
        foreach ($p in $pending) {
            if ($p -match '^\s*#EXTINF:') { $extinf = $p; break }
        }
        $entries.Add([pscustomobject]@{
            Lines = @($pending.ToArray())
            Extinf = $extinf
            Url = $line.Trim()
            Identifier = (Get-ArchiveIdentifier $line.Trim())
        })
        $pending.Clear()
    }
    if ($pending.Count -gt 0) {
        $entries.Add([pscustomobject]@{ Lines=@($pending.ToArray()); Extinf=''; Url=''; Identifier=$null })
    }
    return [pscustomobject]@{ Header=$header; Entries=$entries }
}
function Write-M3UFile {
    param([string]$Path, [string]$Header, [object[]]$Entries)
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add($Header)
    foreach ($entry in $Entries) {
        foreach ($line in $entry.Lines) { $out.Add([string]$line) }
        if ($entry.Url) { $out.Add([string]$entry.Url) }
    }
    [System.IO.File]::WriteAllLines($Path, $out.ToArray(), [System.Text.UTF8Encoding]::new($false))
    $writtenUrlCount = @([System.IO.File]::ReadAllLines($Path) | Where-Object { $_ -match '^https?://' }).Count
    $expectedUrlCount = @($Entries | Where-Object { $_.Url }).Count
    if ($writtenUrlCount -ne $expectedUrlCount) {
        throw "Validation failed for temporary playlist: $Path"
    }
}
function Get-CommercialPath([string]$ProgrammePath) {
    $name = [System.IO.Path]::GetFileName($ProgrammePath)
    if ($name -match '^Programme_') { $commercialName = $name -replace '^Programme_', 'Commercial_' }
    else { $commercialName = 'Commercial_' + $name }
    return (Join-Path $CommercialDir $commercialName)
}
function Backup-File([string]$Path, [string]$Stamp) {
    if (Test-Path -LiteralPath $Path) {
        $dest = Join-Path $BackupDir (([IO.Path]::GetFileName($Path)) + ".$Stamp.bak")
        Copy-Item -LiteralPath $Path -Destination $dest -ErrorAction Stop
        $srcHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
        $bakHash = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
        if ($srcHash -ne $bakHash) { throw "Backup verification failed: $dest" }
        return $dest
    }
    return $null
}
function Get-EntryLanguage {
    param(
        [string]$Extinf,
        [string]$Url,
        [object]$Metadata
    )

    $metaLanguage = ''
    if ($Metadata) {
        foreach ($propertyName in @('language','languages','lang','iso_language')) {
            $property = $Metadata.PSObject.Properties[$propertyName]
            if ($property -and $property.Value) {
                $metaLanguage += ' ' + (@($property.Value) -join ' ')
            } elseif ($Metadata -is [System.Collections.IDictionary] -and $Metadata.Contains($propertyName) -and $Metadata[$propertyName]) {
                $metaLanguage += ' ' + (@($Metadata[$propertyName]) -join ' ')
            }
        }
    }

    $text = "$metaLanguage $Extinf $Url"
    $lower = $text.ToLowerInvariant()

    # Prefer explicit metadata or language tags. Do not guess from ordinary
    # English-looking words: ambiguous entries remain Unknown / Undetermined.
    $patterns = [ordered]@{
        English    = '(?i)(\benglish\b|\beng\b|\blang(?:uage)?\s*[:=]\s*en\b|\[en\]|\(en\))'
        French     = '(?i)(\bfrench\b|\bfrançais\b|\bfrancais\b|\blang(?:uage)?\s*[:=]\s*fr\b|\[fr\]|\(fr\))'
        Spanish    = '(?i)(\bspanish\b|\bespañol\b|\bespanol\b|\blang(?:uage)?\s*[:=]\s*es\b|\[es\]|\(es\))'
        German     = '(?i)(\bgerman\b|\bdeutsch\b|\blang(?:uage)?\s*[:=]\s*de\b|\[de\]|\(de\))'
        Japanese   = '(?i)(\bjapanese\b|\b日本語\b|\blang(?:uage)?\s*[:=]\s*ja\b|\[ja\]|\(ja\))'
        Korean     = '(?i)(\bkorean\b|\b한국어\b|\blang(?:uage)?\s*[:=]\s*ko\b|\[ko\]|\(ko\))'
        Chinese    = '(?i)(\bchinese\b|\bmandarin\b|\b中文\b|\blang(?:uage)?\s*[:=]\s*(zh|chi)\b|\[zh\]|\(zh\))'
        Portuguese = '(?i)(\bportuguese\b|\bportuguês\b|\bportugues\b|\blang(?:uage)?\s*[:=]\s*pt\b|\[pt\]|\(pt\))'
        Russian    = '(?i)(\brussian\b|\bрусский\b|\blang(?:uage)?\s*[:=]\s*ru\b|\[ru\]|\(ru\))'
        Dutch      = '(?i)(\bdutch\b|\bnederlands\b|\blang(?:uage)?\s*[:=]\s*nl\b|\[nl\]|\(nl\))'
        Italian    = '(?i)(\bitalian\b|\bitaliano\b|\blang(?:uage)?\s*[:=]\s*it\b|\[it\]|\(it\))'
    }

    $matches = New-Object System.Collections.Generic.List[string]
    foreach ($language in $patterns.Keys) {
        if ([regex]::IsMatch($lower, $patterns[$language])) {
            $matches.Add([string]$language)
        }
    }
    if ($matches.Count -eq 1) { return $matches[0] }
    return 'Unknown / Undetermined'
}

function Get-LanguageSettings {
    Write-Host ''
    Write-Colour 'LANGUAGE PICKER' Cyan
    Write-Host '1  All languages'
    Write-Host '2  English only'
    Write-Host '3  English plus selected languages'
    Write-Host '4  Selected languages only'
    Write-Host '5  Exclude selected languages'
    $modeInput = Read-Host 'Choose mode [1]'
    if ([string]::IsNullOrWhiteSpace($modeInput)) { $modeInput = '1' }

    $available = @('English','French','Spanish','German','Japanese','Korean','Chinese','Portuguese','Russian','Dutch','Italian')
    $selected = @()
    if ($modeInput -in @('3','4','5')) {
        Write-Host ''
        Write-Host ('Available: ' + ($available -join ', '))
        Write-Host 'Enter language names separated by commas.'
        $raw = Read-Host 'Selected languages'
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $requested = @($raw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            foreach ($item in $requested) {
                $match = $available | Where-Object { $_ -ieq $item } | Select-Object -First 1
                if ($match) { $selected += $match }
                else { Write-Colour "Ignoring unrecognized language: $item" Yellow }
            }
            $selected = @($selected | Select-Object -Unique)
        }
    }

    Write-Host ''
    $unknownAnswer = Read-Host 'Include Unknown / Undetermined entries? [Y/N, default Y]'
    $includeUnknown = ($unknownAnswer -notmatch '^(?i:n|no)$')

    $modeName = switch ($modeInput) {
        '2' { 'English only' }
        '3' { 'English plus selected languages' }
        '4' { 'Selected languages only' }
        '5' { 'Exclude selected languages' }
        default { 'All languages' }
    }
    if ($modeInput -notin @('1','2','3','4','5')) {
        Write-Colour 'Unrecognized mode; using All languages.' Yellow
        $modeInput = '1'
        $modeName = 'All languages'
    }

    return [pscustomobject]@{
        Mode = $modeInput
        ModeName = $modeName
        Selected = @($selected)
        IncludeUnknown = $includeUnknown
    }
}

function Test-LanguageIncluded {
    param(
        [string]$Language,
        [psobject]$Settings
    )

    if ($Language -eq 'Unknown / Undetermined') {
        return [bool]$Settings.IncludeUnknown
    }

    switch ($Settings.Mode) {
        '1' { return $true }
        '2' { return ($Language -eq 'English') }
        '3' { return (($Language -eq 'English') -or ($Settings.Selected -contains $Language)) }
        '4' { return ($Settings.Selected -contains $Language) }
        '5' { return (-not ($Settings.Selected -contains $Language)) }
        default { return $true }
    }
}


function Select-UncertainExportMode {
    Write-Host ''
    Write-Colour 'UNCERTAIN ENTRY HANDLING' Cyan
    Write-Host '1  Commercials only - leave uncertain content and language in the source'
    Write-Host '2  Commercials + export uncertain entries to separate review M3Us'
    $choice = Read-Host 'Choose mode [1]'
    if ([string]::IsNullOrWhiteSpace($choice)) { $choice = '1' }
    if ($choice -notin @('1','2')) {
        Write-Colour 'Invalid selection; using Commercials only.' Yellow
        $choice = '1'
    }
    return ($choice -eq '2')
}

function Show-PreviousScanResults {
    Ensure-Directories
    $files = @(Get-ChildItem -LiteralPath $ReportDir -Filter 'sanitizer-summary-*.json' -File |
        Sort-Object LastWriteTime -Descending)
    if ($files.Count -eq 0) {
        Write-Colour 'No saved scan summaries were found.' Yellow
        return
    }
    $summary = Get-Content -LiteralPath $files[0].FullName -Raw | ConvertFrom-Json
    Write-Host ''
    Write-Colour 'PREVIOUS SCAN RESULTS' Cyan
    Write-Host "Scan time                 : $($summary.ScanTime)"
    Write-Host "Handling mode             : $($summary.HandlingMode)"
    Write-Host "Programme sources scanned : $($summary.SourceCount)"
    Write-Host "Entries in sources        : $($summary.TotalOriginal)"
    Write-Host "Entries language-filtered : $($summary.TotalLanguageSkipped)"
    Write-Host "Confirmed commercials     : $($summary.TotalCommercials)"
    Write-Host "Uncertain content         : $($summary.TotalUncertainContent)"
    Write-Host "Uncertain language        : $($summary.TotalUncertainLanguage)"
    Write-Host "Report                    : $($summary.ReportCsv)"
    Write-Host "Review CSV                : $($summary.ReviewCsv)"
    Write-Host ''
    Write-Colour 'PER-SOURCE RESULTS' Yellow
    foreach ($item in @($summary.Sources)) {
        Write-Host ("{0} | entries={1} | commercials={2} | uncertain-content={3} | uncertain-language={4} | language-skipped={5}" -f
            $item.Source, $item.OriginalCount, $item.ConfirmedCommercials,
            $item.UncertainContent, $item.UncertainLanguage, $item.LanguageSkipped)
        if ($item.UncertainM3U) { Write-Host "    Uncertain M3U: $($item.UncertainM3U)" }
    }
}

function Invoke-Sanitize {
    param([string[]]$Paths, [switch]$Apply, [bool]$ExportUncertain = $false)
    Ensure-Directories
    $cache = Get-Cache
    if ($ExportUncertain -and -not (Test-Path -LiteralPath $UncertainDir -PathType Container)) { New-Item -ItemType Directory -Path $UncertainDir -Force -ErrorAction Stop | Out-Null }
    $languageSettings = Get-LanguageSettings
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $allResults = New-Object System.Collections.Generic.List[object]
    $sourcePlans = New-Object System.Collections.Generic.List[object]
    $sourceNumber = 0

    foreach ($path in $Paths) {
        $sourceNumber++
        Write-Colour "[$sourceNumber/$($Paths.Count)] Scanning $([IO.Path]::GetFileName($path))" Cyan
        $playlist = Read-M3U -Path $path
        $keep = New-Object System.Collections.Generic.List[object]
        $move = New-Object System.Collections.Generic.List[object]
        $review = New-Object System.Collections.Generic.List[object]
        $uncertainExport = New-Object System.Collections.Generic.List[object]
        $uncertainLanguageEntries = New-Object System.Collections.Generic.List[object]
        $languageSkipped = 0
        $processedCount = 0
        $entryNo = 0
        foreach ($entry in $playlist.Entries) {
            $entryNo++
            if (-not $entry.Url) { $keep.Add($entry); continue }
            $metadata = $null
            if ($entry.Identifier) {
                $metadata = Get-LocalMetadata -Identifier $entry.Identifier -Cache $cache
            } else {
                $metadata = $null
            }
            $language = Get-EntryLanguage -Extinf $entry.Extinf -Url $entry.Url -Metadata $metadata
            if ($language -eq 'Unknown / Undetermined') {
                $uncertainLanguageEntries.Add($entry)
                if ($ExportUncertain) { $uncertainExport.Add($entry) }
            }
            if (-not (Test-LanguageIncluded -Language $language -Settings $languageSettings)) {
                # Outside the selected language scope: preserve exactly as-is.
                $keep.Add($entry)
                $languageSkipped++
                if ($language -eq 'Unknown / Undetermined') {
                    $allResults.Add([pscustomobject]@{
                        Source = [IO.Path]::GetFileName($path)
                        Entry = $entryNo
                        Identifier = $entry.Identifier
                        Language = $language
                        Classification = 'Language filtered; retained'
                        Title = if ($entry.Extinf -match '^\s*#EXTINF:[^,]*,(.*)$') { [string]$Matches[1] } else { $entry.Extinf }
                        Url = $entry.Url
                    })
                }
                continue
            }
            $processedCount++
            $classification = Get-EntryClassification -Extinf $entry.Extinf -Url $entry.Url -Metadata $metadata
            switch ($classification) {
                'Commercial' { $move.Add($entry) }
                'Programme'  { $keep.Add($entry) }
                default      {
                    $keep.Add($entry)
                    $review.Add($entry)
                    if ($ExportUncertain) { $uncertainExport.Add($entry) }
                }
            }
            $allResults.Add([pscustomobject]@{
                Source = [IO.Path]::GetFileName($path)
                Entry = $entryNo
                Identifier = $entry.Identifier
                Language = $language
                Classification = $classification
                Title = if ($metadata -and $metadata.title) { [string]$metadata.title } elseif ($entry.Extinf -match '^\s*#EXTINF:[^,]*,(.*)$') { [string]$Matches[1] } else { $entry.Extinf }
                Url = $entry.Url
            })
            if (($entryNo % 250) -eq 0) {
                Save-Cache -Cache $cache
                Write-Host "  Checked $entryNo / $($playlist.Entries.Count) entries..."
            }
        }
        $commercialPath = Get-CommercialPath -ProgrammePath $path
        $existingCommercial = @()
        $commercialHeader = '#EXTM3U'
        if (Test-Path -LiteralPath $commercialPath) {
            $existing = Read-M3U -Path $commercialPath
            $commercialHeader = $existing.Header
            $existingCommercial = @($existing.Entries)
        }
        $seen = @{}
        $combined = New-Object System.Collections.Generic.List[object]
        foreach ($e in $existingCommercial) {
            if ($e.Url) {
                $key = $e.Url.ToLowerInvariant()
                if (-not $seen.ContainsKey($key)) {
                    $combined.Add($e)
                    $seen[$key] = $true
                }
            }
        }
        $added = 0
        foreach ($e in $move) {
            if ($e.Url) {
                $key = $e.Url.ToLowerInvariant()
                if (-not $seen.ContainsKey($key)) {
                    $combined.Add($e)
                    $seen[$key] = $true
                    $added++
                }
            }
        }
        $uncertainM3U = $null
        if ($ExportUncertain -and $uncertainExport.Count -gt 0) {
            $baseName = [IO.Path]::GetFileNameWithoutExtension($path) -replace '[^A-Za-z0-9._-]', '_'
            $uncertainM3U = Join-Path $UncertainDir ("Uncertain_{0}_{1}.m3u" -f $baseName, $stamp)
            $uniqueUncertain = New-Object System.Collections.Generic.List[object]
            $uncertainSeen = @{}
            foreach ($uncertainEntry in $uncertainExport) {
                $uncertainKey = ([string]$uncertainEntry.Url).ToLowerInvariant()
                if (-not $uncertainSeen.ContainsKey($uncertainKey)) {
                    $uniqueUncertain.Add($uncertainEntry)
                    $uncertainSeen[$uncertainKey] = $true
                }
            }
            Write-M3UFile -Path $uncertainM3U -Header '#EXTM3U' -Entries @($uniqueUncertain.ToArray())
        }
        $sourcePlans.Add([pscustomobject]@{
            ProgrammePath = $path
            ProgrammeHeader = $playlist.Header
            Keep = @($keep.ToArray())
            Move = @($move.ToArray())
            Review = @($review.ToArray())
            CommercialPath = $commercialPath
            CommercialHeader = $commercialHeader
            CommercialEntries = @($combined.ToArray())
            NewCommercials = $added
            OriginalCount = $playlist.Entries.Count
            ProcessedCount = $processedCount
            LanguageSkippedCount = $languageSkipped
            UncertainLanguageCount = $uncertainLanguageEntries.Count
            UncertainM3U = $uncertainM3U
        })
        Save-Cache -Cache $cache
    }

    $csv = Join-Path $ReportDir "sanitizer-report-$stamp.csv"
    $allResults | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    $reviewCsv = Join-Path $ReportDir "sanitizer-review-$stamp.csv"
    $allResults | Where-Object { $_.Classification -eq 'Review' -or $_.Language -eq 'Unknown / Undetermined' } |
        Export-Csv -LiteralPath $reviewCsv -NoTypeInformation -Encoding UTF8

    $totalOriginal = ($sourcePlans | Measure-Object OriginalCount -Sum).Sum
    $totalProcessed = ($sourcePlans | ForEach-Object { $_.ProcessedCount } | Measure-Object -Sum).Sum
    $totalLanguageSkipped = ($sourcePlans | ForEach-Object { $_.LanguageSkippedCount } | Measure-Object -Sum).Sum
    $totalMoved = ($sourcePlans | ForEach-Object { $_.Move.Count } | Measure-Object -Sum).Sum
    $totalReview = ($sourcePlans | ForEach-Object { $_.Review.Count } | Measure-Object -Sum).Sum
    $totalUncertainLanguage = ($sourcePlans | ForEach-Object { $_.UncertainLanguageCount } | Measure-Object -Sum).Sum
    $perSource = @()
    foreach ($plan in $sourcePlans) {
        $perSource += [pscustomobject]@{
            Source = [IO.Path]::GetFileName($plan.ProgrammePath)
            OriginalCount = $plan.OriginalCount
            ProcessedCount = $plan.ProcessedCount
            ConfirmedCommercials = $plan.Move.Count
            UncertainContent = $plan.Review.Count
            UncertainLanguage = $plan.UncertainLanguageCount
            LanguageSkipped = $plan.LanguageSkippedCount
            UncertainM3U = $plan.UncertainM3U
        }
    }
    $summary = [pscustomobject]@{
        ScanTime = (Get-Date).ToString('o')
        HandlingMode = if ($ExportUncertain) { 'Commercials + uncertain review export' } else { 'Commercials only; uncertain entries stay in source' }
        UncertainExportMode = [bool]$ExportUncertain
        SourceCount = $sourcePlans.Count
        TotalOriginal = [int]$totalOriginal
        TotalProcessed = [int]$totalProcessed
        TotalLanguageSkipped = [int]$totalLanguageSkipped
        TotalCommercials = [int]$totalMoved
        TotalUncertainContent = [int]$totalReview
        TotalUncertainLanguage = [int]$totalUncertainLanguage
        ReportCsv = $csv
        ReviewCsv = $reviewCsv
        Sources = @($perSource)
    }
    $summaryPath = Join-Path $ReportDir "sanitizer-summary-$stamp.json"
    $summary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $summaryPath -Encoding UTF8

    Write-Host ''
    Write-Colour 'BULK SCAN SUMMARY' Yellow
    Write-Host "Language mode             : $($languageSettings.ModeName)"
    Write-Host "Selected languages        : $(@($languageSettings.Selected) -join ', ')"
    Write-Host "Include Unknown           : $($languageSettings.IncludeUnknown)"
    Write-Host "Programme sources scanned : $($sourcePlans.Count)"
    Write-Host "Entries examined          : $totalProcessed"
    Write-Host "Skipped by language filter: $totalLanguageSkipped"
    Write-Host "Total source entries      : $totalOriginal"
    Write-Colour "Confirmed commercials     : $totalMoved" Cyan
    Write-Colour "Uncertain content         : $totalReview" Yellow
    Write-Colour "Uncertain language        : $totalUncertainLanguage" Yellow
    Write-Host "Handling mode             : $($summary.HandlingMode)"
    Write-Host "Summary                   : $summaryPath"
    Write-Host "Report                    : $csv"
    Write-Host "Review list               : $reviewCsv"

    if (-not $Apply) {
        Write-Colour 'PREVIEW ONLY: no playlists were changed.' Green
        return
    }

    $answer = Read-Host 'Type APPLY to back up and update all listed source pairs'
    if ($answer -cne 'APPLY') {
        Write-Colour 'Cancelled. No playlists were changed.' Yellow
        return
    }

    if (-not (Test-Path -LiteralPath $CommercialDir -PathType Container)) {
        New-Item -ItemType Directory -Path $CommercialDir -Force -ErrorAction Stop | Out-Null
    }
    foreach ($plan in $sourcePlans) {
        if ($plan.Move.Count -eq 0) { continue }
        $backupP = Backup-File -Path $plan.ProgrammePath -Stamp $stamp
        $backupC = Backup-File -Path $plan.CommercialPath -Stamp $stamp
        $tempP = "$($plan.ProgrammePath).sanitizer-tmp"
        $tempC = "$($plan.CommercialPath).sanitizer-tmp"
        $programmeReplaced = $false
        $commercialReplaced = $false
        try {
            Write-M3UFile -Path $tempP -Header $plan.ProgrammeHeader -Entries $plan.Keep
            Write-M3UFile -Path $tempC -Header $plan.CommercialHeader -Entries $plan.CommercialEntries
            # Re-parse both temporary playlists and verify their URL counts before replacement.
            $pCheck = Read-M3U -Path $tempP
            $cCheck = Read-M3U -Path $tempC
            if ($pCheck.Entries.Count -ne $plan.Keep.Count) { throw 'Programme validation count mismatch.' }
            if ($cCheck.Entries.Count -ne $plan.CommercialEntries.Count) { throw 'Commercial validation count mismatch.' }
            if ($backupP -and (Get-FileHash -LiteralPath $backupP -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $plan.ProgrammePath -Algorithm SHA256).Hash) {
                throw 'Programme backup verification failed immediately before replacement.'
            }
            if ($backupC -and (Get-FileHash -LiteralPath $backupC -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $plan.CommercialPath -Algorithm SHA256).Hash) {
                throw 'Commercial backup verification failed immediately before replacement.'
            }
            Move-Item -LiteralPath $tempP -Destination $plan.ProgrammePath -Force
            $programmeReplaced = $true
            Move-Item -LiteralPath $tempC -Destination $plan.CommercialPath -Force
            $commercialReplaced = $true
            Write-Colour "Updated pair: $([IO.Path]::GetFileName($plan.ProgrammePath))" Green
        } catch {
            # Restore either member of the pair if a replacement failed part-way through.
            if ($programmeReplaced -and $backupP -and (Test-Path -LiteralPath $backupP)) {
                Copy-Item -LiteralPath $backupP -Destination $plan.ProgrammePath -Force
            }
            if ($commercialReplaced) {
                if ($backupC -and (Test-Path -LiteralPath $backupC)) {
                    Copy-Item -LiteralPath $backupC -Destination $plan.CommercialPath -Force
                } elseif (Test-Path -LiteralPath $plan.CommercialPath) {
                    Remove-Item -LiteralPath $plan.CommercialPath -Force
                }
            }
            foreach ($t in @($tempP,$tempC)) {
                if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue }
            }
            Write-Colour "FAILED: $($plan.ProgrammePath) :: $($_.Exception.Message)" Red
            Write-Colour 'Backups, if created, remain in the backup folder. Review before retrying.' Yellow
        }
    }
    Write-Colour "Bulk operation finished. Backups: $BackupDir" Green
}

function Show-Menu {
    while ($true) {
        Clear-Host
        Write-Colour 'ARCHIVE-TV PROGRAMME SOURCE SANITIZER v1.3.2' Cyan
        Write-Host 'OFFLINE bulk removal of confirmed commercials from Programme Sources'
        Write-Host ''
        Write-Host '1  Set Programme Source folder path'
        Write-Host '2  Set Commercial destination folder path'
        Write-Host '3  Set Uncertain review folder path'
        Write-Host '4  View registered folder paths'
        Write-Host '5  Previous Scan Results'
        Write-Host '6  Preview ALL Programme Sources'
        Write-Host '7  Preview one Programme Source'
        Write-Host '8  Apply sanitization to ALL Programme Sources'
        Write-Host '9  Apply sanitization to one Programme Source'
        Write-Host '10 Open sanitizer reports folder'
        Write-Host ''
        $choice = Read-Host 'Select'
        switch ($choice) {
            '1' { Set-ProgrammeSourceFolder; Pause-Menu }
            '2' { Set-CommercialDestinationFolder; Pause-Menu }
            '3' { Set-UncertainReviewFolder; Pause-Menu }
            '4' { Show-RegisteredPaths; Pause-Menu }
            '5' { Show-PreviousScanResults; Pause-Menu }
            '6' {
                $files = @(Get-ProgrammeFiles)
                if ($files.Count -eq 0) { Write-Colour 'No Programme Source M3Us found.' Yellow; Pause-Menu; continue }
                $export = Select-UncertainExportMode
                Invoke-Sanitize -Paths @($files.FullName) -ExportUncertain $export
                Pause-Menu
            }
            '7' {
                $files = @(Get-ProgrammeFiles)
                for ($i=0; $i -lt $files.Count; $i++) { Write-Host "$($i+1)  $($files[$i].Name)" }
                $n = 0
                if ([int]::TryParse((Read-Host 'Source number'), [ref]$n) -and $n -ge 1 -and $n -le $files.Count) {
                    $export = Select-UncertainExportMode
                    Invoke-Sanitize -Paths @($files[$n-1].FullName) -ExportUncertain $export
                } else { Write-Colour 'Invalid selection.' Red }
                Pause-Menu
            }
            '8' {
                $files = @(Get-ProgrammeFiles)
                if ($files.Count -eq 0) { Write-Colour 'No Programme Source M3Us found.' Yellow; Pause-Menu; continue }
                $export = Select-UncertainExportMode
                Invoke-Sanitize -Paths @($files.FullName) -Apply -ExportUncertain $export
                Pause-Menu
            }
            '9' {
                $files = @(Get-ProgrammeFiles)
                for ($i=0; $i -lt $files.Count; $i++) { Write-Host "$($i+1)  $($files[$i].Name)" }
                $n = 0
                if ([int]::TryParse((Read-Host 'Source number'), [ref]$n) -and $n -ge 1 -and $n -le $files.Count) {
                    $export = Select-UncertainExportMode
                    Invoke-Sanitize -Paths @($files[$n-1].FullName) -Apply -ExportUncertain $export
                } else { Write-Colour 'Invalid selection.' Red }
                Pause-Menu
            }
            '10' {
                Ensure-Directories
                Start-Process explorer.exe -ArgumentList "`"$ReportDir`""
            }
            '0' { return }
            default { Write-Colour 'Invalid selection.' Red; Start-Sleep -Seconds 1 }
        }
    }
}

if (-not (Test-Path -LiteralPath $Root)) {
    Write-Colour "Archive TV project root not found: $Root" Red
    exit 1
}
Ensure-Directories
Load-PathSettings
if (-not (Test-Path -LiteralPath $ProgrammeDir -PathType Container)) {
    Write-Colour "Programme Source folder not found: $ProgrammeDir" Yellow
    Write-Colour 'Use menu option 1 to register the folder containing your Programme M3U files.' Yellow
}
Show-Menu
