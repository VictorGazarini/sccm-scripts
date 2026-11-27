<#
.SYNOPSIS
  Cria uma Device Collection no SCCM (ConfigMgr) com regra de query WQL.

.DESCRIPTION
  - Get-MinhaQuery        : coloque aqui qualquer WQL.
  - Test-CMQuery          : só valida a query e mostra o que ela retorna.
  - New-CMQueryCollection : cria a collection com a regra de query.

  Por padrão roda em modo SOMENTE VALIDAÇÃO ($SomenteValidar = $true).
  Para criar a collection, troque para $false ou passe -SomenteValidar $false.

.EXAMPLE
  # No ISE: ajuste os valores padrão do param e aperte F5.

.EXAMPLE
  .\New-QueryCollection.ps1 -SiteCode ABC
  .\New-QueryCollection.ps1 -SiteCode ABC -Nome "TESTE - Minha Query" -SomenteValidar $false
#>
[CmdletBinding()]
param(
    [string]$SiteCode = "ABC",                       # <- troque pelo código do seu site
    [string]$Nome = "TESTE - Query via script",
    [string]$LimitingCollectionName = "All Systems",
    [string]$NomeRegra = "Regra via script",
    [int]$RefreshDias = 1,
    [bool]$SomenteValidar = $true                    # <- $false para criar a collection
)

$ErrorActionPreference = "Stop"

# =====================================================================
#  1. SUA QUERY — cole aqui qualquer WQL
#     Dica: monte no Query Designer do console e use "Show Query Language".
# =====================================================================
function Get-MinhaQuery {
@"
select SMS_R_SYSTEM.ResourceID,SMS_R_SYSTEM.ResourceType,SMS_R_SYSTEM.Name,
SMS_R_SYSTEM.SMSUniqueIdentifier,SMS_R_SYSTEM.ResourceDomainORWorkgroup,
SMS_R_SYSTEM.Client from SMS_R_System
where SMS_R_System.Name like "NB-%"
and SMS_R_System.Client = 1
"@
}

# =====================================================================
#  2. VALIDAR — testa sintaxe e mostra o que a query retorna
# =====================================================================
function Test-CMQuery {
    param([Parameter(Mandatory)] [string]$Query)

    Write-Host "`nQuery:" -ForegroundColor Cyan
    Write-Host $Query -ForegroundColor Gray

    if ($Query -notmatch 'SMS_R_SYSTEM\.ResourceID') {
        Write-Host "AVISO: a query não seleciona SMS_R_SYSTEM.ResourceID. Collections de device precisam desse campo." -ForegroundColor Yellow
    }

    try {
        $resultado = @(Invoke-CMWmiQuery -Query $Query -Option Lazy)
    } catch {
        Write-Host "INVÁLIDA: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }

    Write-Host "VÁLIDA: retorna $($resultado.Count) dispositivo(s)." -ForegroundColor Green
    $resultado | Select-Object -First 15 Name, ResourceID | Format-Table -AutoSize | Out-Host
    if ($resultado.Count -gt 15) { Write-Host "... (mostrando 15)" }
    return $true
}

# =====================================================================
#  3. CRIAR — cria a collection com a regra de query
# =====================================================================
function New-CMQueryCollection {
    param(
        [Parameter(Mandatory)] [string]$Nome,
        [Parameter(Mandatory)] [string]$Query,
        [string]$LimitingCollectionName = "All Systems",
        [string]$NomeRegra = "Regra via script",
        [int]$RefreshDias = 1
    )

    if (Get-CMDeviceCollection -Name $Nome) { throw "Collection '$Nome' já existe." }
    if (-not (Get-CMDeviceCollection -Name $LimitingCollectionName)) {
        throw "Limiting collection '$LimitingCollectionName' não existe."
    }

    $agenda = New-CMSchedule -RecurInterval Days -RecurCount $RefreshDias
    $col = New-CMDeviceCollection -Name $Nome -LimitingCollectionName $LimitingCollectionName `
           -RefreshType Periodic -RefreshSchedule $agenda `
           -Comment "Criada via script em $(Get-Date -Format 'dd/MM/yyyy HH:mm') por $env:USERNAME"

    Add-CMDeviceCollectionQueryMembershipRule -CollectionId $col.CollectionID `
        -RuleName $NomeRegra -QueryExpression $Query

    Invoke-CMCollectionUpdate -CollectionId $col.CollectionID
    Write-Host "Collection '$Nome' criada (ID $($col.CollectionID))." -ForegroundColor Green
}

# =====================================================================
#  EXECUÇÃO
#  (usa "return" em vez de "exit" para não fechar o ISE se rodar com F8)
# =====================================================================
$localOriginal = Get-Location
try {
    if (-not (Get-Module ConfigurationManager)) {
        Import-Module (Join-Path $env:SMS_ADMIN_UI_PATH "..\ConfigurationManager.psd1")
    }
    if (-not (Get-PSDrive -Name $SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        Write-Host "Drive '$SiteCode' não encontrado. Abra o console do SCCM uma vez ou confira o SiteCode." -ForegroundColor Red
        return
    }
    Set-Location "$($SiteCode):"

    $query = Get-MinhaQuery

    if (-not (Test-CMQuery -Query $query)) { return }

    if ($SomenteValidar) {
        Write-Host "`nSomente validação. Nada foi criado. Use `$SomenteValidar = `$false para criar." -ForegroundColor Yellow
        return
    }

    New-CMQueryCollection -Nome $Nome -Query $query -LimitingCollectionName $LimitingCollectionName `
        -NomeRegra $NomeRegra -RefreshDias $RefreshDias
}
catch {
    Write-Host "Erro: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    Set-Location $localOriginal
}
