<#
    tiny10 core builder - WINDOWS 10 ONLY

    Adapted from the tiny11 core builder. Differences from the Windows 11 version:
      - Refuses to run on anything that is not Windows 10 (build 10240 - 21999).
        Windows 11 images (build 22000+) are rejected before anything is copied.
      - Removed Windows 11-only tweaks: TPM / Secure Boot / CPU / RAM bypass,
        BypassNRO, Chat icon, Copilot, Dev Home, Start pins policy, LA57 package.
      - boot.wim is no longer modified (Windows 10 setup has no hardware checks).
      - App removal list is the Windows 10 provisioned app list.
      - OneDrive installer is removed from SysWOW64 as well as System32.
      - Added Windows 10 equivalents: News and Interests, Meet Now, Cortana.
      - Fixed bugs: undefined $ScratchDisk, ">null" creating a file named "null",
        hard-coded C:\ paths, bad Rename-Item, wrong ESD index prompt.

    Only amd64 (x64) and arm64 images are supported.
    For test / VM use only: the result cannot be serviced or updated.
#>

if ((Get-ExecutionPolicy) -eq 'Restricted') {
    Write-Host "Your current PowerShell Execution Policy is set to Restricted, which prevents scripts from running. Do you want to change it to RemoteSigned? (yes/no)"
    $response = Read-Host
    if ($response -eq 'yes') {
        Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Confirm:$false
    } else {
        Write-Host "The script cannot be run without changing the execution policy. Exiting..."
        exit
    }
}

# Check and run the script as admin if required
$adminSID = New-Object System.Security.Principal.SecurityIdentifier("S-1-5-32-544")
$adminGroup = $adminSID.Translate([System.Security.Principal.NTAccount])
$myWindowsID = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$myWindowsPrincipal = New-Object System.Security.Principal.WindowsPrincipal($myWindowsID)
$adminRole = [System.Security.Principal.WindowsBuiltInRole]::Administrator
if (-not $myWindowsPrincipal.IsInRole($adminRole)) {
    Write-Host "Restarting tiny10 image creator as admin in a new window, you can close this one."
    $newProcess = New-Object System.Diagnostics.ProcessStartInfo "PowerShell"
    $newProcess.Arguments = "-File `"$PSCommandPath`""
    $newProcess.Verb = "runas"
    [System.Diagnostics.Process]::Start($newProcess) | Out-Null
    exit
}

# ------------------------------------------------------------------
# Helper functions
# ------------------------------------------------------------------
function Set-RegValue {
    param([string]$Key, [string]$Name, [string]$Type, [string]$Data)
    & reg add $Key /v $Name /t $Type /d $Data /f | Out-Null
}

function Remove-RegKey {
    param([string]$Key)
    & reg delete $Key /f 2>$null | Out-Null
}

function Remove-RegValue {
    param([string]$Key, [string]$Name)
    & reg delete $Key /v $Name /f 2>$null | Out-Null
}

function Exit-Build {
    param([string]$Message)
    Write-Host $Message -ForegroundColor Red
    Stop-Transcript | Out-Null
    exit 1
}

Start-Transcript -Path "$PSScriptRoot\tiny10.log"

# Ask the user for input
Write-Host "Welcome to the tiny10 core builder! (Windows 10 ONLY)"
Write-Host "This script generates a significantly reduced Windows 10 image. However, it's not suitable for regular use due to its lack of serviceability - you can't add languages, updates, or features post-creation. tiny10 Core is not a full Windows 10 substitute but a rapid testing or development tool, potentially useful for VM environments."
Write-Host "Windows 10 is no longer supported by Microsoft and this build also disables Windows Update and Defender, so use it only in isolated / test environments."
Write-Host "Do you want to continue? (y/n)"
$answer = Read-Host

if ($answer -ne 'y') {
    Write-Host "You chose not to continue (or entered an invalid option). The script will now exit."
    Stop-Transcript | Out-Null
    exit
}

Write-Host "Off we go..."
Start-Sleep -Seconds 3
Clear-Host

$mainOSDrive      = $env:SystemDrive
$hostArchitecture = $Env:PROCESSOR_ARCHITECTURE
$tiny10Dir        = "$mainOSDrive\tiny10"
$scratchDir       = "$mainOSDrive\scratchdir"

$DriveLetter = Read-Host "Please enter the drive letter for the Windows 10 image"
$DriveLetter = $DriveLetter.Trim().TrimEnd(':', '\') + ":"

# ------------------------------------------------------------------
# Locate the install image and make sure it is Windows 10
# ------------------------------------------------------------------
$sourceWim = "$DriveLetter\sources\install.wim"
$sourceEsd = "$DriveLetter\sources\install.esd"

if (Test-Path $sourceWim) {
    $sourceImage = $sourceWim
} elseif (Test-Path $sourceEsd) {
    $sourceImage = $sourceEsd
} else {
    Exit-Build "Can't find Windows OS installation files (install.wim / install.esd) on drive $DriveLetter. Please enter the correct DVD / ISO drive letter."
}

if (-not (Test-Path "$DriveLetter\sources\boot.wim")) {
    Exit-Build "Can't find boot.wim on drive $DriveLetter. Please enter the correct DVD / ISO drive letter."
}

Write-Host "Getting image information:"
& dism /English /Get-WimInfo "/wimfile:$sourceImage"
$index = Read-Host "Please enter the image index"

$imageInfo = & dism /English /Get-WimInfo "/wimfile:$sourceImage" "/index:$index"
if ($LASTEXITCODE -ne 0) {
    Exit-Build "Could not read image index $index from $sourceImage."
}

$architecture = $null
$osMajor = $null
$osBuild = $null
foreach ($line in $imageInfo) {
    if (-not $architecture -and $line -match '^\s*Architecture : (\S+)') {
        $architecture = $Matches[1].ToLower()
        if ($architecture -eq 'x64') { $architecture = 'amd64' }
    }
    # Note the space before the colon: this skips the DISM tool header ("Version: 10.0.xxxxx")
    if (-not $osBuild -and $line -match '^\s*Version : (\d+)\.(\d+)\.(\d+)') {
        $osMajor = [int]$Matches[1]
        $osBuild = [int]$Matches[3]
    }
}

if (-not $osBuild) {
    Exit-Build "Could not determine the Windows version of the selected image. Exiting..."
}
if ($osMajor -ne 10 -or $osBuild -lt 10240 -or $osBuild -ge 22000) {
    Exit-Build "The selected image is Windows build 10.0.$osBuild. This script only supports Windows 10 (builds 10240 - 21999); Windows 11 images are not supported. Exiting..."
}
if ($architecture -ne 'amd64' -and $architecture -ne 'arm64') {
    Exit-Build "Architecture '$architecture' is not supported. Only 64-bit (amd64 / arm64) Windows 10 images are supported."
}
Write-Host "Selected image: Windows 10 build $osBuild ($architecture)"

# ------------------------------------------------------------------
# Prepare the working copy
# ------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path "$tiny10Dir\sources" | Out-Null

if ($sourceImage -eq $sourceEsd) {
    Write-Host ' '
    Write-Host 'Converting install.esd to install.wim. This may take a while...'
    & dism /Export-Image "/SourceImageFile:$sourceEsd" "/SourceIndex:$index" "/DestinationImageFile:$tiny10Dir\sources\install.wim" /Compress:max /CheckIntegrity
    if ($LASTEXITCODE -ne 0) {
        Exit-Build "Failed to convert install.esd to install.wim."
    }
    # The exported install.wim only contains the chosen edition, as index 1
    $index = 1
}

Write-Host "Copying Windows image..."
Copy-Item -Path "$DriveLetter\*" -Destination $tiny10Dir -Recurse -Force | Out-Null
Set-ItemProperty -Path "$tiny10Dir\sources\install.esd" -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
Remove-Item "$tiny10Dir\sources\install.esd" -Force -ErrorAction SilentlyContinue
Write-Host "Copy complete!"
Start-Sleep -Seconds 2
Clear-Host

Write-Host "Mounting Windows image. This may take a while."
$wimFilePath = "$tiny10Dir\sources\install.wim"
& takeown /F $wimFilePath | Out-Null
& icacls $wimFilePath /grant "$($adminGroup.Value):(F)" | Out-Null
try {
    Set-ItemProperty -Path $wimFilePath -Name IsReadOnly -Value $false -ErrorAction Stop
} catch {
    # Suppress: attribute may already be cleared
}
New-Item -ItemType Directory -Force -Path $scratchDir | Out-Null
& dism /English /mount-image "/imagefile:$wimFilePath" "/index:$index" "/mountdir:$scratchDir"
if ($LASTEXITCODE -ne 0) {
    Exit-Build "Failed to mount the image. Run 'dism /Cleanup-Wim', delete $tiny10Dir and $scratchDir, then try again."
}

$imageIntl = & dism /English /Get-Intl "/Image:$scratchDir"
$languageCode = $null
foreach ($line in $imageIntl) {
    if ($line -match 'Default system UI language : ([a-zA-Z]{2,3}(?:-[a-zA-Z0-9]+)+)') {
        $languageCode = $Matches[1]
        break
    }
}
if ($languageCode) {
    Write-Host "Default system UI language code: $languageCode"
} else {
    Write-Host "Default system UI language code not found."
}
Write-Host "Architecture: $architecture"

Write-Host "Mounting complete! Performing removal of applications..."

# ------------------------------------------------------------------
# Remove provisioned Windows 10 apps
# ------------------------------------------------------------------
$packages = & dism /English "/image:$scratchDir" /Get-ProvisionedAppxPackages |
    ForEach-Object {
        if ($_ -match 'PackageName : (.*)') {
            $Matches[1]
        }
    }

$packagePrefixes = @(
    'Clipchamp.Clipchamp_',
    'Microsoft.3DBuilder_',
    'Microsoft.549981C3F5F10_',          # Cortana
    'Microsoft.BingFinance_',
    'Microsoft.BingNews_',
    'Microsoft.BingSports_',
    'Microsoft.BingWeather_',
    'Microsoft.GamingApp_',
    'Microsoft.GetHelp_',
    'Microsoft.Getstarted_',
    'Microsoft.Messaging_',
    'Microsoft.Microsoft3DViewer_',
    'Microsoft.MicrosoftOfficeHub_',
    'Microsoft.MicrosoftSolitaireCollection_',
    'Microsoft.MixedReality.Portal_',
    'Microsoft.Office.OneNote_',
    'Microsoft.OneConnect_',
    'Microsoft.OutlookForWindows_',
    'Microsoft.People_',
    'Microsoft.PowerAutomateDesktop_',
    'Microsoft.Print3D_',
    'Microsoft.SkypeApp_',
    'Microsoft.Todos_',
    'Microsoft.Wallet_',
    'Microsoft.WindowsAlarms_',
    'microsoft.windowscommunicationsapps_',
    'Microsoft.WindowsFeedbackHub_',
    'Microsoft.WindowsMaps_',
    'Microsoft.WindowsSoundRecorder_',
    'Microsoft.Xbox.TCUI_',
    'Microsoft.XboxApp_',
    'Microsoft.XboxGameOverlay_',
    'Microsoft.XboxGamingOverlay_',
    'Microsoft.XboxSpeechToTextOverlay_',
    'Microsoft.YourPhone_',
    'Microsoft.ZuneMusic_',
    'Microsoft.ZuneVideo_',
    'MicrosoftCorporationII.MicrosoftFamily_',
    'MicrosoftCorporationII.QuickAssist_',
    'MicrosoftTeams_',
    'MSTeams_'
)

$packagesToRemove = $packages | Where-Object {
    $packageName = $_
    $packagePrefixes | Where-Object { $packageName -like "$_*" }
}
foreach ($package in $packagesToRemove) {
    Write-Host "Removing $package :"
    & dism /English "/image:$scratchDir" /Remove-ProvisionedAppxPackage "/PackageName:$package"
}

Write-Host "Removing of system apps complete! Now proceeding to removal of system packages..."
Start-Sleep -Seconds 1
Clear-Host

# ------------------------------------------------------------------
# Remove Windows 10 system packages
# ------------------------------------------------------------------
$packagePatterns = @(
    "Microsoft-Windows-InternetExplorer-Optional-Package~31bf3856ad364e35",
    "Microsoft-Windows-LanguageFeatures-Handwriting-$languageCode-Package~31bf3856ad364e35",
    "Microsoft-Windows-LanguageFeatures-OCR-$languageCode-Package~31bf3856ad364e35",
    "Microsoft-Windows-LanguageFeatures-Speech-$languageCode-Package~31bf3856ad364e35",
    "Microsoft-Windows-LanguageFeatures-TextToSpeech-$languageCode-Package~31bf3856ad364e35",
    "Microsoft-Windows-MediaPlayer-Package~31bf3856ad364e35",
    "Microsoft-Windows-Wallpaper-Content-Extended-FoD-Package~31bf3856ad364e35",
    "Windows-Defender-Client-Package~31bf3856ad364e35~",
    "Microsoft-Windows-WordPad-FoD-Package~",
    "Microsoft-Windows-TabletPCMath-Package~",
    "Microsoft-Windows-StepsRecorder-Package~"
)

# Get all packages
$allPackages = & dism /English "/image:$scratchDir" /Get-Packages /Format:Table
$allPackages = $allPackages -split "`n" | Select-Object -Skip 1

foreach ($packagePattern in $packagePatterns) {
    # Filter the packages to remove
    $matchingPackages = $allPackages | Where-Object { $_ -like "$packagePattern*" }

    foreach ($package in $matchingPackages) {
        # Extract the package identity
        $packageIdentity = ($package -split "\s+")[0]

        Write-Host "Removing $packageIdentity..."
        & dism /English "/image:$scratchDir" /Remove-Package "/PackageName:$packageIdentity"
    }
}

Write-Host "Do you want to enable .NET 3.5? This cannot be done after the image has been created! (y/n)"
$netAnswer = Read-Host

if ($netAnswer -eq 'y') {
    Write-Host "Enabling .NET 3.5..."
    & dism /English "/image:$scratchDir" /enable-feature /featurename:NetFX3 /All "/source:$tiny10Dir\sources\sxs"
    Write-Host ".NET 3.5 has been enabled."
}
elseif ($netAnswer -eq 'n') {
    Write-Host "You chose not to enable .NET 3.5. Continuing..."
}
else {
    Write-Host "Invalid input. Continuing without .NET 3.5."
}

# ------------------------------------------------------------------
# Remove Edge, WebView, WinRE and OneDrive
# ------------------------------------------------------------------
Write-Host "Removing Edge:"
foreach ($edgeDir in @("Edge", "EdgeUpdate", "EdgeCore")) {
    Remove-Item -Path "$scratchDir\Program Files (x86)\Microsoft\$edgeDir" -Recurse -Force -ErrorAction SilentlyContinue
}

$webviewDirs = Get-ChildItem -Path "$scratchDir\Windows\WinSxS" -Filter "$($architecture)_microsoft-edge-webview_31bf3856ad364e35*" -Directory -ErrorAction SilentlyContinue
if ($webviewDirs) {
    foreach ($webviewDir in $webviewDirs) {
        & takeown /f $webviewDir.FullName /r | Out-Null
        & icacls $webviewDir.FullName /grant "$($adminGroup.Value):(F)" /T /C | Out-Null
        Remove-Item -Path $webviewDir.FullName -Recurse -Force
    }
} else {
    Write-Host "Edge WebView folder not found in WinSxS, skipping."
}

$webviewSys32 = "$scratchDir\Windows\System32\Microsoft-Edge-Webview"
if (Test-Path $webviewSys32) {
    & takeown /f $webviewSys32 /r | Out-Null
    & icacls $webviewSys32 /grant "$($adminGroup.Value):(F)" /T /C | Out-Null
    Remove-Item -Path $webviewSys32 -Recurse -Force
}

Write-Host "Removing WinRE"
$recoveryDir = "$scratchDir\Windows\System32\Recovery"
& takeown /f $recoveryDir /r | Out-Null
& icacls $recoveryDir /grant "$($adminGroup.Value):(F)" /T /C | Out-Null
Remove-Item -Path "$recoveryDir\winre.wim" -Force -ErrorAction SilentlyContinue
New-Item -Path "$recoveryDir\winre.wim" -ItemType File -Force | Out-Null

Write-Host "Removing OneDrive:"
# On 64-bit Windows 10 the OneDrive installer lives in SysWOW64; check both locations
foreach ($oneDrivePath in @("$scratchDir\Windows\System32\OneDriveSetup.exe", "$scratchDir\Windows\SysWOW64\OneDriveSetup.exe")) {
    if (Test-Path $oneDrivePath) {
        & takeown /f $oneDrivePath | Out-Null
        & icacls $oneDrivePath /grant "$($adminGroup.Value):(F)" /T /C | Out-Null
        Remove-Item -Path $oneDrivePath -Force
    }
}
Write-Host "Removal complete!"
Start-Sleep -Seconds 2
Clear-Host

# ------------------------------------------------------------------
# Trim WinSxS (this is what makes the image non-serviceable)
# ------------------------------------------------------------------
Write-Host "Taking ownership of the WinSxS folder. This might take a while..."
& takeown /f "$scratchDir\Windows\WinSxS" /r | Out-Null
& icacls "$scratchDir\Windows\WinSxS" /grant "$($adminGroup.Value):(F)" /T /C | Out-Null
Write-Host "Complete!"
Start-Sleep -Seconds 2
Clear-Host

Write-Host "Preparing..."
$sourceDirectory      = "$scratchDir\Windows\WinSxS"
$destinationDirectory = "$scratchDir\Windows\WinSxS_edit"
New-Item -Path $destinationDirectory -ItemType Directory | Out-Null

if ($architecture -eq "amd64") {
    $dirsToCopy = @(
        "x86_microsoft.windows.common-controls_6595b64144ccf1df_*",
        "x86_microsoft.windows.gdiplus_6595b64144ccf1df_*",
        "x86_microsoft.windows.i..utomation.proxystub_6595b64144ccf1df_*",
        "x86_microsoft.windows.isolationautomation_6595b64144ccf1df_*",
        "x86_microsoft-windows-s..ngstack-onecorebase_31bf3856ad364e35_*",
        "x86_microsoft-windows-s..stack-termsrv-extra_31bf3856ad364e35_*",
        "x86_microsoft-windows-servicingstack_31bf3856ad364e35_*",
        "x86_microsoft-windows-servicingstack-inetsrv_*",
        "x86_microsoft-windows-servicingstack-onecore_*",
        "amd64_microsoft.vc80.crt_1fc8b3b9a1e18e3b_*",
        "amd64_microsoft.vc90.crt_1fc8b3b9a1e18e3b_*",
        "amd64_microsoft.windows.c..-controls.resources_6595b64144ccf1df_*",
        "amd64_microsoft.windows.common-controls_6595b64144ccf1df_*",
        "amd64_microsoft.windows.gdiplus_6595b64144ccf1df_*",
        "amd64_microsoft.windows.i..utomation.proxystub_6595b64144ccf1df_*",
        "amd64_microsoft.windows.isolationautomation_6595b64144ccf1df_*",
        "amd64_microsoft-windows-s..stack-inetsrv-extra_31bf3856ad364e35_*",
        "amd64_microsoft-windows-s..stack-msg.resources_31bf3856ad364e35_*",
        "amd64_microsoft-windows-s..stack-termsrv-extra_31bf3856ad364e35_*",
        "amd64_microsoft-windows-servicingstack_31bf3856ad364e35_*",
        "amd64_microsoft-windows-servicingstack-inetsrv_31bf3856ad364e35_*",
        "amd64_microsoft-windows-servicingstack-msg_31bf3856ad364e35_*",
        "amd64_microsoft-windows-servicingstack-onecore_31bf3856ad364e35_*",
        "Catalogs",
        "FileMaps",
        "Fusion",
        "InstallTemp",
        "Manifests",
        "x86_microsoft.vc80.crt_1fc8b3b9a1e18e3b_*",
        "x86_microsoft.vc90.crt_1fc8b3b9a1e18e3b_*",
        "x86_microsoft.windows.c..-controls.resources_6595b64144ccf1df_*"
    )
}
else {
    # arm64
    $dirsToCopy = @(
        "arm64_microsoft-windows-servicingstack-onecore_31bf3856ad364e35_*",
        "Catalogs",
        "FileMaps",
        "Fusion",
        "InstallTemp",
        "Manifests",
        "SettingsManifests",
        "Temp",
        "x86_microsoft.vc80.crt_1fc8b3b9a1e18e3b_*",
        "x86_microsoft.vc90.crt_1fc8b3b9a1e18e3b_*",
        "x86_microsoft.windows.c..-controls.resources_6595b64144ccf1df_*",
        "x86_microsoft.windows.common-controls_6595b64144ccf1df_*",
        "x86_microsoft.windows.gdiplus_6595b64144ccf1df_*",
        "x86_microsoft.windows.i..utomation.proxystub_6595b64144ccf1df_*",
        "x86_microsoft.windows.isolationautomation_6595b64144ccf1df_*",
        "arm_microsoft.windows.c..-controls.resources_6595b64144ccf1df_*",
        "arm_microsoft.windows.common-controls_6595b64144ccf1df_*",
        "arm_microsoft.windows.gdiplus_6595b64144ccf1df_*",
        "arm_microsoft.windows.i..utomation.proxystub_6595b64144ccf1df_*",
        "arm_microsoft.windows.isolationautomation_6595b64144ccf1df_*",
        "arm64_microsoft.vc80.crt_1fc8b3b9a1e18e3b_*",
        "arm64_microsoft.vc90.crt_1fc8b3b9a1e18e3b_*",
        "arm64_microsoft.windows.c..-controls.resources_6595b64144ccf1df_*",
        "arm64_microsoft.windows.common-controls_6595b64144ccf1df_*",
        "arm64_microsoft.windows.gdiplus_6595b64144ccf1df_*",
        "arm64_microsoft.windows.i..utomation.proxystub_6595b64144ccf1df_*",
        "arm64_microsoft.windows.isolationautomation_6595b64144ccf1df_*",
        "arm64_microsoft-windows-servicing-adm_31bf3856ad364e35_*",
        "arm64_microsoft-windows-servicingcommon_31bf3856ad364e35_*",
        "arm64_microsoft-windows-servicing-onecore-uapi_31bf3856ad364e35_*",
        "arm64_microsoft-windows-servicingstack_31bf3856ad364e35_*",
        "arm64_microsoft-windows-servicingstack-inetsrv_31bf3856ad364e35_*",
        "arm64_microsoft-windows-servicingstack-msg_31bf3856ad364e35_*"
    )
}

# Copy each directory
foreach ($dir in $dirsToCopy) {
    $sourceDirs = Get-ChildItem -Path $sourceDirectory -Filter $dir -Directory
    foreach ($sourceDir in $sourceDirs) {
        $destDir = Join-Path -Path $destinationDirectory -ChildPath $sourceDir.Name
        Write-Host "Copying $($sourceDir.FullName) to $destDir"
        Copy-Item -Path $sourceDir.FullName -Destination $destDir -Recurse -Force
    }
}

Write-Host "Deleting WinSxS. This may take a while..."
Remove-Item -Path "$scratchDir\Windows\WinSxS" -Recurse -Force

Rename-Item -Path "$scratchDir\Windows\WinSxS_edit" -NewName "WinSxS"
Write-Host "Complete!"

# ------------------------------------------------------------------
# Registry tweaks (Windows 10)
# ------------------------------------------------------------------
Write-Host "Loading registry..."
& reg load HKLM\zCOMPONENTS "$scratchDir\Windows\System32\config\COMPONENTS" | Out-Null
& reg load HKLM\zDEFAULT    "$scratchDir\Windows\System32\config\default"    | Out-Null
& reg load HKLM\zNTUSER     "$scratchDir\Users\Default\ntuser.dat"           | Out-Null
& reg load HKLM\zSOFTWARE   "$scratchDir\Windows\System32\config\SOFTWARE"   | Out-Null
& reg load HKLM\zSYSTEM     "$scratchDir\Windows\System32\config\SYSTEM"     | Out-Null

Write-Host "Disabling Sponsored Apps:"
$cdm = 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
$cdmValues = @(
    'OemPreInstalledAppsEnabled',
    'PreInstalledAppsEnabled',
    'PreInstalledAppsEverEnabled',
    'SilentInstalledAppsEnabled',
    'ContentDeliveryAllowed',
    'FeatureManagementEnabled',
    'SoftLandingEnabled',
    'SubscribedContentEnabled',
    'SubscribedContent-310093Enabled',
    'SubscribedContent-338388Enabled',
    'SubscribedContent-338389Enabled',
    'SubscribedContent-338393Enabled',
    'SubscribedContent-353694Enabled',
    'SubscribedContent-353696Enabled',
    'SystemPaneSuggestionsEnabled'
)
foreach ($value in $cdmValues) {
    Set-RegValue $cdm $value 'REG_DWORD' '0'
}
Remove-RegKey "$cdm\Subscriptions"
Remove-RegKey "$cdm\SuggestedApps"
$cloudContent = 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\CloudContent'
Set-RegValue $cloudContent 'DisableWindowsConsumerFeatures'      'REG_DWORD' '1'
Set-RegValue $cloudContent 'DisableConsumerAccountStateContent'  'REG_DWORD' '1'
Set-RegValue $cloudContent 'DisableCloudOptimizedContent'        'REG_DWORD' '1'
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\PushToInstall' 'DisablePushToInstall' 'REG_DWORD' '1'
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\MRT' 'DontOfferThroughWUAU' 'REG_DWORD' '1'

Write-Host "Disabling Reserved Storage:"
Set-RegValue 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager' 'ShippedWithReserves' 'REG_DWORD' '0'

Write-Host "Disabling BitLocker Device Encryption"
Set-RegValue 'HKLM\zSYSTEM\ControlSet001\Control\BitLocker' 'PreventDeviceEncryption' 'REG_DWORD' '1'

Write-Host "Disabling Windows 10 taskbar extras (News and Interests, Meet Now) and Cortana:"
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'HideSCAMeetNow' 'REG_DWORD' '1'
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Windows Search' 'AllowCortana' 'REG_DWORD' '0'

Write-Host "Removing Edge related registries"
Remove-RegKey 'HKEY_LOCAL_MACHINE\zSOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'
Remove-RegKey 'HKEY_LOCAL_MACHINE\zSOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge Update'

Write-Host "Disabling OneDrive folder backup"
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 'REG_DWORD' '1'
Remove-RegValue 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\Run' 'OneDriveSetup'

Write-Host "Disabling Telemetry:"
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\Speech_OneCore\Settings\OnlineSpeechPrivacy' 'HasAccepted' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\Input\TIPC' 'Enabled' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\InputPersonalization' 'RestrictImplicitInkCollection' 'REG_DWORD' '1'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\InputPersonalization' 'RestrictImplicitTextCollection' 'REG_DWORD' '1'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\InputPersonalization\TrainedDataStore' 'HarvestContacts' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zNTUSER\Software\Microsoft\Personalization\Settings' 'AcceptedPrivacyPolicy' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zSYSTEM\ControlSet001\Services\dmwappushservice' 'Start' 'REG_DWORD' '4'

Write-Host "Prevents installation of the new Outlook:"
$outlookUpdate = 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Orchestrator\UScheduler\OutlookUpdate'
Set-RegValue $outlookUpdate 'workCompleted' 'REG_DWORD' '1'
Remove-RegKey 'HKLM\zSOFTWARE\Microsoft\WindowsUpdate\Orchestrator\UScheduler_Oobe\OutlookUpdate'
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Windows Mail' 'PreventRun' 'REG_DWORD' '1'

Write-Host "Disabling Edge sidebar and search box web suggestions"
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Edge' 'HubsSidebarEnabled' 'REG_DWORD' '0'
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 'REG_DWORD' '1'

Write-Host "Prevents installation of Teams:"
Set-RegValue 'HKLM\zSOFTWARE\Policies\Microsoft\Teams' 'DisableInstallation' 'REG_DWORD' '1'

Write-Host "Deleting scheduled task definition files..."
$tasksPath = "$scratchDir\Windows\System32\Tasks"

# Application Compatibility Appraiser
Remove-Item -Path "$tasksPath\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser" -Force -ErrorAction SilentlyContinue
# Customer Experience Improvement Program (removes the entire folder and all tasks within it)
Remove-Item -Path "$tasksPath\Microsoft\Windows\Customer Experience Improvement Program" -Recurse -Force -ErrorAction SilentlyContinue
# Program Data Updater
Remove-Item -Path "$tasksPath\Microsoft\Windows\Application Experience\ProgramDataUpdater" -Force -ErrorAction SilentlyContinue
# Chkdsk Proxy
Remove-Item -Path "$tasksPath\Microsoft\Windows\Chkdsk\Proxy" -Force -ErrorAction SilentlyContinue
# Windows Error Reporting (QueueReporting)
Remove-Item -Path "$tasksPath\Microsoft\Windows\Windows Error Reporting\QueueReporting" -Force -ErrorAction SilentlyContinue
Write-Host "Task files have been deleted."

Write-Host "Disabling Windows Update..."
$runOnce = 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
Set-RegValue $runOnce 'StopWUPostOOBE1'    'REG_SZ' 'net stop wuauserv'
Set-RegValue $runOnce 'StopWUPostOOBE2'    'REG_SZ' 'sc stop wuauserv'
Set-RegValue $runOnce 'StopWUPostOOBE3'    'REG_SZ' 'sc config wuauserv start= disabled'
Set-RegValue $runOnce 'DisableWUPostOOBE1' 'REG_SZ' 'reg add HKLM\SYSTEM\CurrentControlSet\Services\wuauserv /v Start /t REG_DWORD /d 4 /f'
Set-RegValue $runOnce 'DisableWUPostOOBE2' 'REG_SZ' 'reg add HKLM\SYSTEM\ControlSet001\Services\wuauserv /v Start /t REG_DWORD /d 4 /f'
$wuPolicy = 'HKLM\zSOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
Set-RegValue $wuPolicy 'DoNotConnectToWindowsUpdateInternetLocations' 'REG_DWORD' '1'
Set-RegValue $wuPolicy 'DisableWindowsUpdateAccess'                   'REG_DWORD' '1'
Set-RegValue $wuPolicy 'WUServer'                                     'REG_SZ'    'localhost'
Set-RegValue $wuPolicy 'WUStatusServer'                               'REG_SZ'    'localhost'
Set-RegValue $wuPolicy 'UpdateServiceUrlAlternate'                    'REG_SZ'    'localhost'
Set-RegValue "$wuPolicy\AU" 'UseWUServer'  'REG_DWORD' '1'
Set-RegValue "$wuPolicy\AU" 'NoAutoUpdate' 'REG_DWORD' '1'
Set-RegValue 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\OOBE' 'DisableOnline' 'REG_DWORD' '1'
Set-RegValue 'HKLM\zSYSTEM\ControlSet001\Services\wuauserv' 'Start' 'REG_DWORD' '4'
Remove-RegKey 'HKLM\zSYSTEM\ControlSet001\Services\WaaSMedicSVC'
Remove-RegKey 'HKLM\zSYSTEM\ControlSet001\Services\UsoSvc'

Write-Host "Disabling Windows Defender"
$defenderServices = @("WinDefend", "WdNisSvc", "WdNisDrv", "WdFilter", "Sense")
foreach ($service in $defenderServices) {
    # Not every Windows 10 build has every service (e.g. Sense on very old builds)
    if (Test-Path "HKLM:\zSYSTEM\ControlSet001\Services\$service") {
        Set-RegValue "HKLM\zSYSTEM\ControlSet001\Services\$service" 'Start' 'REG_DWORD' '4'
    }
}
Set-RegValue 'HKLM\zSOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' 'SettingsPageVisibility' 'REG_SZ' 'hide:windowsdefender;windowsupdate'

Write-Host "Enabling Local Accounts / unattended setup:"
$unattendSource = "$PSScriptRoot\autounattend.xml"
if (Test-Path $unattendSource) {
    Copy-Item -Path $unattendSource -Destination "$scratchDir\Windows\System32\Sysprep\autounattend.xml" -Force | Out-Null
    Write-Host "autounattend.xml found next to the script and copied into the image."
} else {
    Write-Host "No autounattend.xml next to the script - skipping."
}

Write-Host "Tweaking complete!"
Write-Host "Unmounting Registry..."
[gc]::Collect()
Start-Sleep -Seconds 1
& reg unload HKLM\zCOMPONENTS | Out-Null
& reg unload HKLM\zDEFAULT    | Out-Null
& reg unload HKLM\zNTUSER     | Out-Null
& reg unload HKLM\zSOFTWARE   | Out-Null
& reg unload HKLM\zSYSTEM     | Out-Null

# ------------------------------------------------------------------
# Finalize the install image
# ------------------------------------------------------------------
Write-Host "Cleaning up image..."
& dism /English "/image:$scratchDir" /Cleanup-Image /StartComponentCleanup /ResetBase | Out-Null
Write-Host "Cleanup complete."
Write-Host ' '
Write-Host "Unmounting image..."
& dism /English /unmount-image "/mountdir:$scratchDir" /commit
if ($LASTEXITCODE -ne 0) {
    Exit-Build "Failed to unmount / commit the image. Check the log at $PSScriptRoot\tiny10.log"
}

Write-Host "Exporting image..."
& dism /English /Export-Image "/SourceImageFile:$tiny10Dir\sources\install.wim" "/SourceIndex:$index" "/DestinationImageFile:$tiny10Dir\sources\install2.wim" /compress:max
if ($LASTEXITCODE -ne 0) {
    Exit-Build "Failed to export the modified image."
}
Remove-Item -Path "$tiny10Dir\sources\install.wim" -Force
Rename-Item -Path "$tiny10Dir\sources\install2.wim" -NewName "install.wim"

# Windows 10 setup has no TPM / Secure Boot / CPU checks, so boot.wim is left untouched.
Write-Host "Windows image completed."
Start-Sleep -Seconds 2
Clear-Host

Write-Host "Exporting ESD. This may take a while..."
& dism /Export-Image "/SourceImageFile:$tiny10Dir\sources\install.wim" /SourceIndex:1 "/DestinationImageFile:$tiny10Dir\sources\install.esd" /Compress:recovery
if ($LASTEXITCODE -ne 0) {
    Exit-Build "Failed to export install.esd."
}
Remove-Item "$tiny10Dir\sources\install.wim" -Force -ErrorAction SilentlyContinue

# ------------------------------------------------------------------
# Build the ISO
# ------------------------------------------------------------------
Write-Host "The tiny10 image is now completed. Proceeding with the making of the ISO..."
Write-Host "Creating ISO image..."
$ADKDepTools = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\$hostArchitecture\Oscdimg"
$localOSCDIMGPath = "$PSScriptRoot\oscdimg.exe"

if ([System.IO.Directory]::Exists($ADKDepTools)) {
    Write-Host "Will be using oscdimg.exe from system ADK."
    $OSCDIMG = "$ADKDepTools\oscdimg.exe"
} else {
    Write-Host "ADK folder not found. Will be using bundled oscdimg.exe."

    $url = "https://msdl.microsoft.com/download/symbols/oscdimg.exe/3D44737265000/oscdimg.exe"

    if (-not (Test-Path -Path $localOSCDIMGPath)) {
        Write-Host "Downloading oscdimg.exe..."
        Invoke-WebRequest -Uri $url -OutFile $localOSCDIMGPath

        if (Test-Path $localOSCDIMGPath) {
            Write-Host "oscdimg.exe downloaded successfully."
        } else {
            Exit-Build "Failed to download oscdimg.exe."
        }
    } else {
        Write-Host "oscdimg.exe already exists locally."
    }

    $OSCDIMG = $localOSCDIMGPath
}

if ($architecture -eq 'amd64') {
    # BIOS + UEFI
    $bootData = "-bootdata:2#p0,e,b$tiny10Dir\boot\etfsboot.com#pEF,e,b$tiny10Dir\efi\microsoft\boot\efisys.bin"
} else {
    # arm64 is UEFI only
    $bootData = "-bootdata:1#pEF,e,b$tiny10Dir\efi\microsoft\boot\efisys.bin"
}

& "$OSCDIMG" '-m' '-o' '-u2' '-udfver102' $bootData $tiny10Dir "$PSScriptRoot\tiny10.iso"

# Finishing up
Write-Host "Creation completed! Press Enter to exit the script..."
Read-Host "Press Enter to continue"
Write-Host "Performing Cleanup..."
Remove-Item -Path $tiny10Dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path $scratchDir -Recurse -Force -ErrorAction SilentlyContinue

# Stop the transcript
Stop-Transcript

exit
