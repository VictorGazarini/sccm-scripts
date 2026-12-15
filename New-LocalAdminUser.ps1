#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Cria um usuário local e o coloca no grupo de administradores da máquina.

.DESCRIPTION
  1. Declare o nome e a senha em Get-AdminLocalConfig (ou passe por parâmetro).
  2. Rode como administrador, ou distribua pelo SCCM (roda como SYSTEM).

  Pode rodar mais de uma vez: se o usuário já existir, só garante que ele está no
  grupo de administradores. A senha dele só é trocada com -AtualizarSenha.

  Código de saída: 0 = sucesso, 1 = erro.

.EXAMPLE
  .\New-LocalAdminUser.ps1
  # usa o nome e a senha declarados em Get-AdminLocalConfig

.EXAMPLE
  .\New-LocalAdminUser.ps1 -Usuario "suporte.local" -Senha "SuaSenhaAqui"

.EXAMPLE
  .\New-LocalAdminUser.ps1 -AtualizarSenha
  # se o usuário já existir, troca também a senha
#>
[CmdletBinding()]
param(
    [string]$Usuario,          # opcional, substitui o valor da configuração
    [string]$Senha,            # opcional, substitui o valor da configuração
    [switch]$AtualizarSenha    # troca a senha se o usuário já existir
)

$ErrorActionPreference = "Stop"

# =====================================================================
#  CONFIGURAÇÃO — edite só aqui
#  Não suba este arquivo para o GitHub com a senha preenchida.
# =====================================================================
function Get-AdminLocalConfig {
    [pscustomobject]@{
        Usuario          = ''                                  # até 20 caracteres
        Senha            = ''                                  # use aspas simples: $ não é interpretado
        NomeCompleto     = 'Administrador local'
        Descricao        = 'Conta de administrador local (TI)' # até 48 caracteres
        SenhaNuncaExpira = $true
    }
}

# =====================================================================
#  64 BITS
#  Pacotes do SCCM podem abrir o PowerShell de 32 bits, que não tem o
#  módulo LocalAccounts. Nesse caso, roda de novo em 64 bits.
# =====================================================================
if ($env:PROCESSOR_ARCHITEW6432) {
    $argumentos = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $PSCommandPath)
    if ($Usuario)        { $argumentos += "-Usuario", $Usuario }
    if ($Senha)          { $argumentos += "-Senha", $Senha }
    if ($AtualizarSenha) { $argumentos += "-AtualizarSenha" }
    & "$env:WINDIR\SysNative\WindowsPowerShell\v1.0\powershell.exe" @argumentos
    exit $LASTEXITCODE
}

# =====================================================================
#  FUNÇÕES
# =====================================================================
function Test-Configuracao {
    param([Parameter(Mandatory)] $Config)

    if (-not $Config.Usuario) { throw "Declare o nome do usuário em Get-AdminLocalConfig ou use -Usuario." }
    if (-not $Config.Senha)   { throw "Declare a senha em Get-AdminLocalConfig ou use -Senha." }
    if ($Config.Usuario.Length -gt 20) { throw "O nome do usuário passa de 20 caracteres." }
    if ($Config.Usuario -match '["/\\\[\]:;|=,+*?<>@]') { throw "O nome do usuário tem caractere inválido." }

    # Controlador de domínio não tem usuário local: a conta seria criada no AD
    if ((Get-CimInstance Win32_OperatingSystem).ProductType -eq 2) {
        throw "Esta máquina é um controlador de domínio. Nada foi alterado."
    }
}

function Set-UsuarioLocal {
    param([Parameter(Mandatory)] $Config, [switch]$AtualizarSenha)

    $senhaSegura = ConvertTo-SecureString $Config.Senha -AsPlainText -Force
    $existente   = Get-LocalUser | Where-Object { $_.Name -eq $Config.Usuario }

    if (-not $existente) {
        $novo = @{
            Name                 = $Config.Usuario
            Password             = $senhaSegura
            FullName             = $Config.NomeCompleto
            Description          = $Config.Descricao
            PasswordNeverExpires = $Config.SenhaNuncaExpira
            AccountNeverExpires  = $true
        }
        New-LocalUser @novo
        Write-Host "Usuário '$($Config.Usuario)' criado." -ForegroundColor Green
        return
    }

    if ($AtualizarSenha) {
        $existente | Set-LocalUser -Password $senhaSegura
        Write-Host "Usuário '$($Config.Usuario)' já existia: senha atualizada." -ForegroundColor Yellow
    }
    else {
        Write-Host "Usuário '$($Config.Usuario)' já existe: senha mantida (use -AtualizarSenha para trocar)." -ForegroundColor Yellow
    }
    if (-not $existente.Enabled) {
        Write-Host "Atenção: a conta está desabilitada e continua assim." -ForegroundColor Yellow
    }
    $existente
}

function Add-AoGrupoAdministradores {
    param([Parameter(Mandatory)] $UsuarioLocal)

    # Busca pelo SID: funciona com Windows em português (Administradores) e inglês (Administrators)
    $grupo = Get-LocalGroup -SID "S-1-5-32-544"
    try {
        Add-LocalGroupMember -SID "S-1-5-32-544" -Member $UsuarioLocal
        Write-Host "Adicionado ao grupo '$($grupo.Name)'." -ForegroundColor Green
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike "MemberExists*") { throw }
        Write-Host "Já estava no grupo '$($grupo.Name)'." -ForegroundColor Yellow
    }
}

# =====================================================================
#  EXECUÇÃO
# =====================================================================
try {
    $config = Get-AdminLocalConfig
    if ($Usuario) { $config.Usuario = $Usuario }
    if ($Senha)   { $config.Senha   = $Senha }

    Test-Configuracao -Config $config
    $usuarioLocal = Set-UsuarioLocal -Config $config -AtualizarSenha:$AtualizarSenha
    Add-AoGrupoAdministradores -UsuarioLocal $usuarioLocal
    exit 0
}
catch {
    Write-Host "ERRO: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
