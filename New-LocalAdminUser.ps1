#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Cria um usuário local e o coloca no grupo de administradores da máquina.

.DESCRIPTION
  1. Declare o nome e a senha em Get-AdminLocalConfig (ou passe por parâmetro).
  2. Rode como administrador, ou distribua como app Win32 do Intune ou pacote do
     SCCM (nos dois casos roda como SYSTEM).

  Pode rodar mais de uma vez: se o usuário já existir, só garante que ele está no
  grupo de administradores. A senha dele só é trocada com -AtualizarSenha.
  Se o nome só mudou em maiúsculas/minúsculas, a conta existente é renomeada.

  Código de saída: 0 = sucesso, 1 = erro.
  Log: New-LocalAdminUser.log, na pasta de logs do Intune (ou em C:\Windows\Temp
  se a máquina não tiver o agente do Intune). A senha nunca vai para o log.

.EXAMPLE
  .\New-LocalAdminUser.ps1
  # usa o nome e a senha declarados em Get-AdminLocalConfig

.EXAMPLE
  .\New-LocalAdminUser.ps1 -Usuario "suporte.local" -Senha "SuaSenhaAqui"

.EXAMPLE
  .\New-LocalAdminUser.ps1 -AtualizarSenha
  # se o usuário já existir, troca também a senha

.EXAMPLE
  .\New-LocalAdminUser.ps1 -Desinstalar
  # remove o usuário (só se tiver sido criado por este script)
#>
[CmdletBinding()]
param(
    [string]$Usuario,          # opcional, substitui o valor da configuração
    [string]$Senha,            # opcional, substitui o valor da configuração
    [switch]$AtualizarSenha,   # troca a senha se o usuário já existir
    [switch]$Desinstalar       # remove o usuário criado por este script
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
#  Intune (Win32) e pacotes do SCCM podem abrir o PowerShell de 32 bits, sem o
#  módulo LocalAccounts. Nesse caso, roda de novo em 64 bits.
# =====================================================================
if ($env:PROCESSOR_ARCHITEW6432) {
    $argumentos = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $PSCommandPath)
    if ($Usuario)        { $argumentos += "-Usuario", $Usuario }
    if ($Senha)          { $argumentos += "-Senha", $Senha }
    if ($AtualizarSenha) { $argumentos += "-AtualizarSenha" }
    if ($Desinstalar)    { $argumentos += "-Desinstalar" }
    & "$env:WINDIR\SysNative\WindowsPowerShell\v1.0\powershell.exe" @argumentos
    exit $LASTEXITCODE
}

# =====================================================================
#  FUNÇÕES
# =====================================================================
function Write-Log {
    param([Parameter(Mandatory)] [string]$Mensagem, [string]$Cor = "Gray")

    Write-Host $Mensagem -ForegroundColor $Cor
    $pasta = "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs"
    if (-not (Test-Path $pasta)) { $pasta = "$env:WINDIR\Temp" }
    $linha = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Mensagem
    # Falha no log não pode derrubar a instalação
    Add-Content -Path "$pasta\New-LocalAdminUser.log" -Value $linha -Encoding UTF8 -ErrorAction SilentlyContinue
}

function Test-Configuracao {
    param([Parameter(Mandatory)] $Config, [switch]$SemSenha)

    if (-not $Config.Usuario) { throw "Declare o nome do usuário em Get-AdminLocalConfig ou use -Usuario." }
    if (-not $Config.Senha -and -not $SemSenha) { throw "Declare a senha em Get-AdminLocalConfig ou use -Senha." }
    if ($Config.Usuario.Length -gt 20) { throw "O nome do usuário passa de 20 caracteres." }
    if ($Config.Usuario -match '["/\\\[\]:;|=,+*?<>@]') { throw "O nome do usuário tem caractere inválido." }

    # Controlador de domínio não tem usuário local: a conta seria criada no AD
    if ((Get-CimInstance Win32_OperatingSystem).ProductType -eq 2) {
        throw "Esta máquina é um controlador de domínio. Nada foi alterado."
    }
}

function Rename-UsuarioLocal {
    param([Parameter(Mandatory)] $UsuarioLocal, [Parameter(Mandatory)] [string]$NovoNome)

    # Mesma conta (mesmo SID): senha, grupos e perfil são mantidos
    $sid    = $UsuarioLocal.SID
    $antigo = $UsuarioLocal.Name
    try { Rename-LocalUser -SID $sid -NewName $NovoNome } catch { }

    # Se o Windows não aceitar a troca direta, passa por um nome temporário
    if ((Get-LocalUser -SID $sid).Name -cne $NovoNome) {
        Rename-LocalUser -SID $sid -NewName ("tmp" + (Get-Random -Minimum 100000 -Maximum 999999))
        try { Rename-LocalUser -SID $sid -NewName $NovoNome }
        catch {
            Rename-LocalUser -SID $sid -NewName $antigo
            throw
        }
    }
    Write-Log "Usuário '$antigo' renomeado para '$NovoNome'." Green
    Get-LocalUser -SID $sid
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
        Write-Log "Usuário '$($Config.Usuario)' criado." Green
        return
    }

    # -cne diferencia maiúsculas de minúsculas
    if ($existente.Name -cne $Config.Usuario) {
        $existente = Rename-UsuarioLocal -UsuarioLocal $existente -NovoNome $Config.Usuario
    }

    if ($AtualizarSenha) {
        $existente | Set-LocalUser -Password $senhaSegura
        Write-Log "Usuário '$($Config.Usuario)' já existia: senha atualizada." Yellow
    }
    else {
        Write-Log "Usuário '$($Config.Usuario)' já existe: senha mantida (use -AtualizarSenha para trocar)." Yellow
    }
    if (-not $existente.Enabled) {
        Write-Log "Atenção: a conta está desabilitada e continua assim." Yellow
    }
    $existente
}

function Add-AoGrupoAdministradores {
    param([Parameter(Mandatory)] $UsuarioLocal)

    # Busca pelo SID: funciona com Windows em português (Administradores) e inglês (Administrators)
    $grupo = Get-LocalGroup -SID "S-1-5-32-544"
    try {
        Add-LocalGroupMember -SID "S-1-5-32-544" -Member $UsuarioLocal
        Write-Log "Adicionado ao grupo '$($grupo.Name)'." Green
    }
    catch {
        if ($_.FullyQualifiedErrorId -notlike "MemberExists*") { throw }
        Write-Log "Já estava no grupo '$($grupo.Name)'." Yellow
    }
}

function Remove-UsuarioLocal {
    param([Parameter(Mandatory)] $Config)

    $existente = Get-LocalUser | Where-Object { $_.Name -eq $Config.Usuario }
    if (-not $existente) {
        Write-Log "Usuário '$($Config.Usuario)' não existe: nada a remover." Yellow
        return
    }
    # A descrição identifica as contas deste script e protege as que já existiam antes
    if ($existente.Description -ne $Config.Descricao) {
        throw "Usuário '$($Config.Usuario)' não foi criado por este script (descrição diferente). Nada foi removido."
    }
    $existente | Remove-LocalUser
    Write-Log "Usuário '$($Config.Usuario)' removido." Green
}

# =====================================================================
#  EXECUÇÃO
# =====================================================================
try {
    $config = Get-AdminLocalConfig
    if ($Usuario) { $config.Usuario = $Usuario }
    if ($Senha)   { $config.Senha   = $Senha }

    Test-Configuracao -Config $config -SemSenha:$Desinstalar
    if ($Desinstalar) {
        Remove-UsuarioLocal -Config $config
        exit 0
    }
    $usuarioLocal = Set-UsuarioLocal -Config $config -AtualizarSenha:$AtualizarSenha
    Add-AoGrupoAdministradores -UsuarioLocal $usuarioLocal
    exit 0
}
catch {
    Write-Log "ERRO: $($_.Exception.Message)" Red
    exit 1
}
