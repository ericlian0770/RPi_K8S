# Optional: Disable persistent command history so your PSK isn't saved in plaintext locally
Set-PSReadlineOption –HistorySaveStyle SaveNothing

# Create the L2TP/IPsec VPN connection
Add-VpnConnection -Name 'My IPsec VPN' `
  -ServerAddress 'Your_VPN_Server_IP' `
  -L2tpPsk 'Your_VPN_IPsec_PSK' `
  -TunnelType L2tp `
  -EncryptionLevel Required `
  -AuthenticationMethod Chap,MSChapv2 `
  -Force `
  -RememberCredential `
  -PassThru
