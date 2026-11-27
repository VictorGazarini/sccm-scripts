<#
.SYNOPSIS
  Cria Device Collections no SCCM (ConfigMgr) a partir de uma biblioteca de queries WQL.

.DESCRIPTION
  1. Configure o site UMA vez em Get-CMSiteConfig.
  2. Coloque suas queries como arquivos .wql na pasta "queries".
  3. Rode o script (F5 no ISE), escolha a query pelo número, confira a validação
     e confirme a criação.

  Nunca é preciso editar o script para usar uma query nova: basta criar o .wql.

.EXAMPLE
  .\New-QueryCollection.ps1
  # menu interativo

.EXAMPLE
  .\New-QueryCollection.ps1 -Query Notebooks-Win11
  # pula o menu e usa queries\Notebooks-Win11.wql
#>
[CmdletBinding()]
param(
    [string]$Query,                                       # nome do .wql (opcional, pula o menu)
    [string]$PastaQueries = (Join-Path $PSScriptRoot "queries")
)

$ErrorActionPreference = "Stop"

# =====================================================================
#  CONFIGURAÇÃO DO SITE — edite só aqui
# =====================================================================
function Get-CMSiteConfig {
    [pscustomobject]@{
        SiteCode   = "ABC"                       # código do site
        SiteServer = "sccm01.dominio.local"      # servidor do SMS Provider
        LimitingPadrao = "All Systems"           # usada quando o .wql não define
        RefreshDiasPadrao = 1                    # refresh periódico padrão (dias)
    }
}

# =====================================================================
#  CONEXÃO
# =====================================================================
function Connect-CMSite {
    param([Parameter(Mandatory)] $Config)

    if (-not (Get-Module ConfigurationManager)) {
        if (-not $env:SMS_ADMIN_UI_PATH) { throw "Console do SCCM não encontrado nesta máquina." }
        Import-Module (Join-Path $env:SMS_ADMIN_UI_PATH "..\ConfigurationManager.psd1")
    }
    if (-not (Get-PSDrive -Name $Config.SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        New-PSDrive -Name $Config.SiteCode -PSProvider CMSite -Root $Config.SiteServer -Scope Global | Out-Null
    }
    Set-Location "$($Config.SiteCode):"
    Write-Host "Conectado ao site $($Config.SiteCode) ($($Config.SiteServer))" -ForegroundColor Green
}

# =====================================================================
#  BIBLIOTECA DE QUERIES
#  Formato do .wql:
#     # Nome: NB - Windows 11          (nome sugerido da collection)
#     # Descricao: Notebooks com Win11
#     # Limiting: All Systems          (opcional)
#     # RefreshDias: 1                 (opcional)
#     select ... from SMS_R_System where ...
# =====================================================================
function Read-WqlFile {
    param([Parameter(Mandatory)] [System.IO.FileInfo]$Arquivo)

    $linhas = Get-Content -Path $Arquivo.FullName -Encoding UTF8
    $meta = @{}
    $corpo = foreach ($l in $linhas) {
        if ($l -match '^\s*#\s*(\w+)\s*:\s*(.+?)\s*$') { $meta[$Matches[1]] = $Matches[2] }
        elseif ($l -match '^\s*#') { }            # comentário comum, ignora
        elseif ($l.Trim()) { $l.Trim() }
    }

    [pscustomobject]@{
        Arquivo     = $Arquivo.BaseName
        Nome        = if ($meta.Nome) { $meta.Nome } else { $Arquivo.BaseName }
        Descricao   = $meta.Descricao
        Limiting    = $meta.Limiting
        RefreshDias = $meta.RefreshDias
        Wql         = ($corpo -join " ")
    }
}

function Get-QueryLibrary {
    param([Parameter(Mandatory)] [string]$Pasta)

    if (-not (Test-Path $Pasta)) { throw "Pasta de queries não encontrada: $Pasta" }
    $arquivos = Get-ChildItem -Path $Pasta -Filter *.wql | Sort-Object Name
    if (-not $arquivos) { throw "Nenhum arquivo .wql em $Pasta" }
    $arquivos | ForEach-Object { Read-WqlFile -Arquivo $_ }
}

function Select-QueryFromLibrary {
    param([Parameter(Mandatory)] [object[]]$Biblioteca)

    Write-Host "`nQueries disponíveis:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Biblioteca.Count; $i++) {
        $q = $Biblioteca[$i]
        $desc = if ($q.Descricao) { " - $($q.Descricao)" } else { "" }
        Write-Host ("  {0,2}) {1}{2}" -f ($i + 1), $q.Arquivo, $desc)
    }
    Write-Host "   Q) Sair"

    while ($true) {
        $resp = Read-Host "`nEscolha"
        if ($resp -match '^[qQ]$') { return $null }
        $n = 0
        if ([int]::TryParse($resp, [ref]$n) -and $n -ge 1 -and $n -le $Biblioteca.Count) {
            return $Biblioteca[$n - 1]
        }
        Write-Host "Opção inválida." -ForegroundColor Yellow
    }
}

# =====================================================================
#  HELPERS DE PERGUNTA
# =====================================================================
function Read-ComPadrao {
    param([string]$Pergunta, [string]$Padrao)
    $r = Read-Host "$Pergunta [$Padrao]"
    if ([string]::IsNullOrWhiteSpace($r)) { $Padrao } else { $r.Trim() }
}

function Read-SimNao {
    param([string]$Pergunta)
    while ($true) {
        $r = Read-Host "$Pergunta (S/N)"
        if ($r -match '^[sS]') { return $true }
        if ($r -match '^[nN]') { return $false }
    }
}

# =====================================================================
#  VALIDAR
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
#  CRIAR
# =====================================================================
function New-CMQueryCollection {
    param(
        [Parameter(Mandatory)] [string]$Nome,
        [Parameter(Mandatory)] [string]$Query,
        [Parameter(Mandatory)] [string]$LimitingCollectionName,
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
#  (usa "return" em vez de "exit" para não fechar o ISE)
# =====================================================================
$localOriginal = Get-Location
try {
    $config = Get-CMSiteConfig
    $biblioteca = @(Get-QueryLibrary -Pasta $PastaQueries)
    Connect-CMSite -Config $config

    do {
        if ($Query) {
            $escolhida = $biblioteca | Where-Object { $_.Arquivo -eq $Query }
            if (-not $escolhida) { throw "Query '$Query' não encontrada em $PastaQueries" }
            $Query = $null        # depois da primeira vez, volta para o menu
        } else {
            $escolhida = Select-QueryFromLibrary -Biblioteca $biblioteca
            if (-not $escolhida) { break }
        }

        if (Test-CMQuery -Query $escolhida.Wql) {
            if (Read-SimNao "`nCriar collection com essa query?") {
                $nome     = Read-ComPadrao "Nome da collection" $escolhida.Nome
                $limiting = Read-ComPadrao "Limiting collection" $(if ($escolhida.Limiting) { $escolhida.Limiting } else { $config.LimitingPadrao })
                $refresh  = if ($escolhida.RefreshDias) { [int]$escolhida.RefreshDias } else { $config.RefreshDiasPadrao }

                try {
                    New-CMQueryCollection -Nome $nome -Query $escolhida.Wql -LimitingCollectionName $limiting `
                        -NomeRegra $escolhida.Arquivo -RefreshDias $refresh
                } catch {
                    Write-Host "Erro ao criar: $($_.Exception.Message)" -ForegroundColor Red
                }
            } else {
                Write-Host "Nada foi criado." -ForegroundColor Yellow
            }
        }
    } while (Read-SimNao "`nUsar outra query?")
}
catch {
    Write-Host "Erro: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    Set-Location $localOriginal
}
