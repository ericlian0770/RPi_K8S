#Requires -Version 5.1
<#
.SYNOPSIS
    Creates or updates a Windows L2TP/IPsec VPN connection safely without hardcoding credentials.
.DESCRIPTION
    Modernized replacement for legacy Win_Shell_VPN_con.ps1.
    Fixes invalid Unicode dash, parameterizes connection settings, and prompts securely for the PSK.
.EXAMPLE
    .\setup-l2tp-vpn.ps1 -Name 'Home VPN' -ServerAddress 'vpn.example.com'
.EXAMPLE
    .\setup-l2tp-vpn.ps1 -Name 'Office VPN' -ServerAddress '203.0.113.10' -SplitTunnel -DisableHistory
#>
[CmdletBinding()]
param(
    [string]$Name = 'My IPsec VPN',

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ServerAddress,

    [SecureString]$Psk,

    [switch]$SplitTunnel,

    [switch]$DisableHistory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($DisableHistory -and (Get-Command Set-PSReadLineOption -ErrorAction SilentlyContinue)) {
    Set-PSReadLineOption -HistorySaveStyle SaveNothing
    Write-Host 'PSReadLine persistent history disabled for this session.' -ForegroundColor Yellow
}

if (-not $Psk) {
    $Psk = Read-Host -Prompt "Enter L2TP/IPsec Pre-Shared Key (PSK) for '$Name'" -AsSecureString
}

$plainPsk = [System.Net.NetworkCredential]::new('', $Psk).Password
if ([string]::IsNullOrWhiteSpace($plainPsk)) {
    Write-Error 'PSK cannot be empty.'
    exit 1
}

try {
    $existing = Get-VpnConnection -Name $Name -ErrorAction SilentlyContinue
    if ($existing) {
        Write-Host "Removing existing VPN connection '$Name' before recreating..." -ForegroundColor Yellow
        Remove-VpnConnection -Name $Name -Force
    }

    $vpnParams = @{
        Name                 = $Name
        ServerAddress        = $ServerAddress
        L2tpPsk              = $plainPsk
        TunnelType           = 'L2tp'
        EncryptionLevel      = 'Required'
        AuthenticationMethod = @('Chap', 'MSChapv2')
        SplitTunneling       = [bool]$SplitTunnel
        RememberCredential   = $true
        Force                = $true
        PassThru             = $true
    }

    $conn = Add-VpnConnection @vpnParams
    Write-Host "`nVPN connection '$($conn.Name)' configured for server '$($conn.ServerAddress)'." -ForegroundColor Green
    Write-Host "Note: If your VPN server is behind NAT and fails to connect, verify registry DWORD:" -ForegroundColor DarkGray
    Write-Host "  HKLM:\SYSTEM\CurrentControlSet\Services\PolicyAgent\AssumeUDPEncapsulationContextOnSendRule = 2" -ForegroundColor DarkGray
} finally {
    $plainPsk = $null
}
