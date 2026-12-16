<#
.SYNOPSIS
  Regra de detecção do New-LocalAdminUser.ps1 para app Win32 do Intune.

.DESCRIPTION
  Detecta o app quando o usuário local está no grupo de administradores.
  Detectado = texto na saída + código 0. Não detectado = código 1.

  Usa net.exe em vez de Get-LocalGroupMember porque esse cmdlet pode falhar no
  PowerShell 5.1 quando o grupo tem SIDs não resolvidos, comuns em máquinas do Entra ID.
#>

# Use o MESMO nome declarado em Get-AdminLocalConfig, com as mesmas maiúsculas e minúsculas
$Usuario = ''

if (-not $Usuario) { exit 1 }

# Busca pelo SID: funciona com Windows em português e inglês
$grupo = (Get-CimInstance Win32_Group -Filter "LocalAccount=True AND SID='S-1-5-32-544'").Name
if (-not $grupo) { exit 1 }

# Contas locais aparecem sem prefixo; as de domínio aparecem como DOMINIO\nome
$membros = net.exe localgroup $grupo | ForEach-Object { $_.Trim() }

# -ccontains diferencia maiúsculas: nome com a grafia antiga = não detectado, e o Intune
# roda a instalação de novo para renomear
if ($membros -ccontains $Usuario) {
    Write-Output "Usuário '$Usuario' é administrador local."
    exit 0
}
exit 1
