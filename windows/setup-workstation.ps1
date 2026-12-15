#Requires -Version 5.1
<#
.SYNOPSIS
    Provisions a Windows developer workstation using winget and optionally enables WSL2 + Ubuntu.
.DESCRIPTION
    Modernized replacement for legacy win.ps with verified winget package IDs,
    non-interactive agreement flags, administrator privilege checks, and clean error reporting.
.EXAMPLE
    .\setup-workstation.ps1
.EXAMPLE
    .\setup-workstation.ps1 -SkipWSL
.EXAMPLE
    .\setup-workstation.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [switch]$SkipApps,
    [switch]$SkipGeminiCLI,
    [switch]$SkipWSL,
    [string]$WslDistro = 'Ubuntu',
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

$Packages = @(
    # Core Development & AI Tools
    @{ Category = 'Dev & AI'; Id = 'Microsoft.VisualStudioCode' }
    @{ Category = 'Dev & AI'; Id = 'Google.Antigravity' }
    @{ Category = 'Dev & AI'; Id = 'Anthropic.Claude' }
    @{ Category = 'Dev & AI'; Id = 'Anthropic.ClaudeCode' }
    @{ Category = 'Dev & AI'; Id = '9NT1R1C2HH7J'; Source = 'msstore'; Name = 'OpenAI ChatGPT' }
    @{ Category = 'Dev & AI'; Id = 'Microsoft.VisualStudio.Community' }
    @{ Category = 'Dev & AI'; Id = 'Git.Git' }
    @{ Category = 'Dev & AI'; Id = 'OpenJS.NodeJS.LTS' }
    @{ Category = 'Dev & AI'; Id = 'Python.Python.3.13' }
    @{ Category = 'Dev & AI'; Id = 'Rustlang.Rustup' }
    @{ Category = 'Dev & AI'; Id = 'Anysphere.Cursor' }

    # Browsers & Network
    @{ Category = 'Network';  Id = 'Google.Chrome' }
    @{ Category = 'Network';  Id = 'Microsoft.Edge' }
    @{ Category = 'Network';  Id = 'OpenVPNTechnologies.OpenVPNConnect' }
    @{ Category = 'Network';  Id = 'Cloudflare.Warp' }

    # Utilities & Hardware
    @{ Category = 'Utility';  Id = '7zip.7zip' }
    @{ Category = 'Utility';  Id = 'AnyDeskSoftwareGmbH.AnyDesk' }
    @{ Category = 'Utility';  Id = 'Balena.Etcher' }
    @{ Category = 'Utility';  Id = 'Logitech.OptionsPlus' }
    @{ Category = 'Utility';  Id = 'pCloudAG.pCloudDrive' }

    # Communication & Productivity
    @{ Category = 'Apps';     Id = 'LINE.LINE' }
    @{ Category = 'Apps';     Id = 'Microsoft.OneDrive' }
)

if (-not $SkipApps) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Error 'winget is not available. Install "App Installer" from the Microsoft Store first.'
        exit 1
    }

    $succeeded = @()
    $failed = @()

    foreach ($pkg in $Packages) {
        $id = $pkg.Id
        $source = if ($pkg.ContainsKey('Source')) { $pkg.Source } else { 'winget' }
        $label = if ($pkg.ContainsKey('Name')) { "$($pkg.Name) ($id)" } else { $id }
        Write-Host "[$($pkg.Category)] Installing $label..." -ForegroundColor Cyan

        if ($DryRun) {
            Write-Host "  [DRY-RUN] winget install --id $id --exact --source $source --accept-package-agreements --accept-source-agreements" -ForegroundColor DarkGray
            $succeeded += $id
            continue
        }

        & winget install --id $id --exact --source $source --accept-package-agreements --accept-source-agreements
        # Exit code 0 = installed; -1978335189 (0x8A15002B) = already installed with no applicable upgrade
        if ($LASTEXITCODE -eq 0 -or $LASTEXITCODE -eq -1978335189) {
            $succeeded += $id
        } else {
            Write-Warning "Failed to install $id (exit code $LASTEXITCODE)."
            $failed += $id
        }
    }

    Write-Host "`nPackage installation complete. Succeeded: $($succeeded.Count), Failed: $($failed.Count)." -ForegroundColor Green
    if ($failed.Count -gt 0) {
        Write-Warning "Failed packages: $($failed -join ', ')"
    }
}

if (-not $SkipGeminiCLI) {
    $npmAiPkgs = @('@google/gemini-cli', '@openai/codex')
    Write-Host "`n[Dev & AI] Installing AI CLIs ($($npmAiPkgs -join ', '))..." -ForegroundColor Cyan
    if ($DryRun) {
        foreach ($npmPkg in $npmAiPkgs) {
            Write-Host "  [DRY-RUN] npm install -g $npmPkg" -ForegroundColor DarkGray
        }
    } else {
        $npmCmd = Get-Command npm -ErrorAction SilentlyContinue
        if (-not $npmCmd -and (Test-Path "$env:ProgramFiles\nodejs\npm.cmd")) {
            $env:Path = "$env:ProgramFiles\nodejs;$env:Path"
            $npmCmd = Get-Command npm -ErrorAction SilentlyContinue
        }
        if ($npmCmd) {
            foreach ($npmPkg in $npmAiPkgs) {
                & npm install -g $npmPkg
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "$npmPkg installed successfully." -ForegroundColor Green
                } else {
                    Write-Warning "Failed to install $npmPkg (exit code $LASTEXITCODE)."
                }
            }
        } else {
            Write-Warning "npm not found in PATH yet. Restart PowerShell after Node.js installation and run: npm install -g $($npmAiPkgs -join ' ')"
        }
    }
}

if (-not $SkipWSL) {
    Write-Host "`nConfiguring WSL2 ($WslDistro)..." -ForegroundColor Cyan

    if ($DryRun) {
        Write-Host "  [DRY-RUN] wsl --install -d $WslDistro" -ForegroundColor DarkGray
    } else {
        if (-not (Test-IsAdministrator)) {
            Write-Warning 'Enabling WSL features typically requires an elevated (Administrator) PowerShell prompt.'
        }

        $wslCmd = Get-Command wsl -ErrorAction SilentlyContinue
        if ($wslCmd) {
            Write-Host "WSL is available. Installing distribution '$WslDistro'..." -ForegroundColor Cyan
            & wsl --install -d $WslDistro
        } else {
            if (-not (Test-IsAdministrator)) {
                Write-Error 'Administrator privileges are required to enable WSL and Virtual Machine Platform features.'
                exit 1
            }

            Write-Host 'Enabling Virtual Machine Platform and WSL features...' -ForegroundColor Yellow
            & dism.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart
            & dism.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart
            & wsl --install -d $WslDistro
        }

        Write-Host '--------------------------------------------------------' -ForegroundColor Green
        Write-Host 'WSL setup triggered!' -ForegroundColor Green
        Write-Host 'Please RESTART your computer if prompted to finalize WSL2.' -ForegroundColor Yellow
        Write-Host "After rebooting, launch $WslDistro to finish Linux user setup." -ForegroundColor Yellow
        Write-Host '--------------------------------------------------------' -ForegroundColor Green
    }
}
