﻿<#
.SYNOPSIS
  Cria (ou atualiza) uma Device Collection no SCCM com os dispositivos de um grupo do Entra ID.

.DESCRIPTION
  1. Configure o site UMA vez em Get-CMSiteConfig.
  2. Rode o script (F5 no ISE). Um menu pergunta tudo:
       - trecho do nome do grupo -> lista numerada -> escolha
       - nome da collection, limiting e pasta (Enter aceita o padrão)
       - resumo e confirmação antes de criar
  3. Os membros vêm do Graph de forma transitiva (inclui grupos aninhados, igual às
     atribuições do Intune). O script casa os nomes com o SCCM numa única query e
     adiciona regras diretas em lotes. Rodar de novo adiciona só os dispositivos novos.
  4. Gera um CSV com os nomes do grupo que não foram encontrados no SCCM.

.EXAMPLE
  .\Import-EntraGroupToCMCollection.ps1
  # menu interativo

.NOTES
  Requisitos: módulo Microsoft.Graph (v2+), console do SCCM instalado e permissão
  no RBAC para criar collections.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

# =====================================================================
#  CONFIGURAÇÃO DO SITE — edite só aqui
# =====================================================================
function Get-CMSiteConfig {
    [pscustomobject]@{
        SiteCode       = "ABC"                    # código do site
        SiteServer     = "sccm01.dominio.local"   # servidor do SMS Provider
        LimitingPadrao = "All Workstations"       # use a collection do seu escopo
        PastaPadrao    = "Intune"                 # pasta em Device Collections ("" = raiz)
        PastaRelatorio = "C:\temp"                # onde salvar o CSV de não encontrados
        TamanhoLote    = 500                      # regras diretas por lote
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
#  CONEXÕES
# =====================================================================
function Connect-Graph {
    if (-not (Get-MgContext)) {
        Connect-MgGraph -Scopes "GroupMember.Read.All","Device.Read.All" -NoWelcome
    }
    Write-Host "Conectado ao Graph como $((Get-MgContext).Account)" -ForegroundColor Green
}

function Connect-CMSite {
    param([Parameter(Mandatory)] $Config)

    if (-not (Get-Module ConfigurationManager)) {
        if (-not $env:SMS_ADMIN_UI_PATH) { throw "Console do SCCM não encontrado nesta máquina." }
        Import-Module (Join-Path $env:SMS_ADMIN_UI_PATH "..\ConfigurationManager.psd1")
    }
    if (-not (Get-PSDrive -Name $Config.SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        New-PSDrive -Name $Config.SiteCode -PSProvider CMSite -Root $Config.SiteServer -Scope Global | Out-Null
    }
    Write-Host "Conectado ao site $($Config.SiteCode) ($($Config.SiteServer))" -ForegroundColor Green
}

# =====================================================================
#  ESCOLHA DO GRUPO
# =====================================================================
function Select-EntraGroup {
    while ($true) {
        $termo = Read-Host "`nTrecho do nome do grupo (Q = sair)"
        if ($termo -match '^[qQ]$') { return $null }
        if ([string]::IsNullOrWhiteSpace($termo)) { continue }

        $grupos = @(Get-MgGroup -Search "`"displayName:$($termo.Trim())`"" -ConsistencyLevel eventual -All `
            -Property "id,displayName,membershipRule" | Sort-Object DisplayName)
        if (-not $grupos) { Write-Host "Nenhum grupo encontrado." -ForegroundColor Yellow; continue }

        Write-Host "`nGrupos encontrados:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $grupos.Count; $i++) {
            $tipo = if ($grupos[$i].MembershipRule) { "dinâmico" } else { "atribuído" }
            Write-Host ("  {0,2}) {1}  ({2})" -f ($i + 1), $grupos[$i].DisplayName, $tipo)
        }
        Write-Host "   B) Buscar de novo"

        while ($true) {
            $resp = Read-Host "`nEscolha"
            if ($resp -match '^[bB]$') { break }
            $n = 0
            if ([int]::TryParse($resp, [ref]$n) -and $n -ge 1 -and $n -le $grupos.Count) {
                return $grupos[$n - 1]
            }
            Write-Host "Opção inválida." -ForegroundColor Yellow
        }
    }
}

# =====================================================================
#  CASAR GRUPO x SCCM
# =====================================================================
function Get-GroupDeviceNames {
    param([Parameter(Mandatory)] $Grupo)
    Write-Host "Lendo membros do grupo..." -ForegroundColor DarkGray
    Get-MgGroupTransitiveMemberAsDevice -GroupId $Grupo.Id -All -Property "displayName" |
        ForEach-Object { "$($_.DisplayName)".Trim() } |
        Where-Object { $_ } | Sort-Object -Unique
}

function Get-CMSystemList {
    param([Parameter(Mandatory)] $Config)

    # 1a tentativa: WMI via DCOM (mesmo caminho do console, sem precisar de WinRM)
    try {
        $opt = New-CimSessionOption -Protocol Dcom
        $sessao = New-CimSession -ComputerName $Config.SiteServer -SessionOption $opt
        try {
            Get-CimInstance -CimSession $sessao `
                -Namespace "root\sms\site_$($Config.SiteCode)" `
                -Query "SELECT ResourceId, Name, Obsolete FROM SMS_R_System" |
                ForEach-Object { [pscustomobject]@{ Name = $_.Name; ResourceId = $_.ResourceId; Obsolete = $_.Obsolete } }
        } finally {
            Remove-CimSession $sessao
        }
        return
    } catch {
        Write-Host "WMI direto falhou ($($_.Exception.Message))." -ForegroundColor Yellow
        Write-Host "Usando Get-CMDevice (mais lento, respeita o RBAC)..." -ForegroundColor Yellow
    }

    # 2a tentativa: cmdlet do console
    $loc = Get-Location
    Set-Location "$($Config.SiteCode):"
    try {
        Get-CMDevice -Fast |
            ForEach-Object { [pscustomobject]@{ Name = $_.Name; ResourceId = $_.ResourceID; Obsolete = [int]$_.IsObsolete } }
    } finally {
        Set-Location $loc
    }
}

function Resolve-CMResourceIds {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)] [string[]]$Nomes)

    Write-Host "Consultando o SCCM..." -ForegroundColor DarkGray
    $res = Get-CMSystemList -Config $Config

    $map = @{}
    foreach ($r in $res) {
        if ($r.Obsolete -eq 1 -or -not $r.Name) { continue }
        if (-not $map.ContainsKey($r.Name)) { $map[$r.Name] = @() }
        $map[$r.Name] += $r.ResourceId
    }

    $ids = New-Object System.Collections.Generic.List[int]
    $naoEncontrados = New-Object System.Collections.Generic.List[string]
    foreach ($n in $Nomes) {
        if ($map.ContainsKey($n)) { $map[$n] | ForEach-Object { $ids.Add($_) } }
        else { $naoEncontrados.Add($n) }
    }
    [pscustomobject]@{ Ids = @($ids | Sort-Object -Unique); NaoEncontrados = @($naoEncontrados) }
}

# =====================================================================
#  CRIAR / ATUALIZAR COLLECTION
# =====================================================================
function Move-ToFolder {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)] $Collection, [string]$Pasta)

    if ([string]::IsNullOrWhiteSpace($Pasta)) { return }
    $atual = "$($Config.SiteCode):\DeviceCollection"
    foreach ($parte in ($Pasta.Trim('\') -split '\\')) {
        if (-not (Test-Path "$atual\$parte")) {
            New-Item -Path $atual -Name $parte -ItemType Folder | Out-Null
            Write-Host "Pasta criada: $atual\$parte" -ForegroundColor DarkGray
        }
        $atual = "$atual\$parte"
    }
    Move-CMObject -FolderPath $atual -InputObject $Collection
    Write-Host "Collection movida para: $atual" -ForegroundColor Green
}

function Sync-CMCollection {
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] [string]$Nome,
        [Parameter(Mandatory)] [string]$Limiting,
        [string]$Pasta,
        [Parameter(Mandatory)] [int[]]$Ids
    )

    $col = Get-CMDeviceCollection -Name $Nome
    if (-not $col) {
        $col = New-CMDeviceCollection -Name $Nome -LimitingCollectionName $Limiting -RefreshType Manual
        Write-Host "Collection '$Nome' criada (ID $($col.CollectionID))." -ForegroundColor Green
        Move-ToFolder -Config $Config -Collection $col -Pasta $Pasta
    } else {
        Write-Host "Collection '$Nome' já existe (ID $($col.CollectionID)): só adicionando os novos." -ForegroundColor Yellow
    }

    $existentes = @(Get-CMDeviceCollectionDirectMembershipRule -CollectionId $col.CollectionID |
        Select-Object -ExpandProperty ResourceId)
    $novos = @($Ids | Where-Object { $existentes -notcontains $_ })
    if (-not $novos) { Write-Host "Nenhum dispositivo novo para adicionar."; return }

    $lote = [int]$Config.TamanhoLote
    for ($i = 0; $i -lt $novos.Count; $i += $lote) {
        $batch = $novos[$i..([Math]::Min($i + $lote, $novos.Count) - 1)]
        try {
            Add-CMDeviceCollectionDirectMembershipRule -CollectionId $col.CollectionID -ResourceId $batch
            Write-Host ("  Lote {0}: {1} adicionados" -f ([int]($i / $lote) + 1), $batch.Count)
        } catch {
            Write-Warning "Falha no lote iniciando em $i : $($_.Exception.Message)"
        }
    }
    Invoke-CMCollectionUpdate -CollectionId $col.CollectionID
    Write-Host "Membership update disparado." -ForegroundColor Green
}

function Export-NaoEncontrados {
    param([Parameter(Mandatory)] $Config, [string]$Nome, [string[]]$Lista)

    if (-not $Lista) { return }
    $pasta = $Config.PastaRelatorio
    if (-not (Test-Path $pasta)) { New-Item -ItemType Directory -Path $pasta | Out-Null }
    $arquivo = Join-Path $pasta ("NaoEncontrados_{0}.csv" -f ($Nome -replace '[\\/:*?"<>|]', '_'))
    $Lista | ForEach-Object { [pscustomobject]@{ Name = $_ } } |
        Export-Csv $arquivo -NoTypeInformation -Encoding UTF8
    Write-Host "Lista de não encontrados: $arquivo" -ForegroundColor Yellow
}

# =====================================================================
#  MENU PRINCIPAL
# =====================================================================
$config = Get-CMSiteConfig
Connect-Graph
Connect-CMSite -Config $config
$localOriginal = Get-Location

try {
    do {
        $grupo = Select-EntraGroup
        if (-not $grupo) { break }

        $nomes = @(Get-GroupDeviceNames -Grupo $grupo)
        if (-not $nomes) {
            Write-Host "O grupo não tem dispositivos (só usuários ou vazio)." -ForegroundColor Yellow
            continue
        }
        $r = Resolve-CMResourceIds -Config $config -Nomes $nomes

        Write-Host "`nGrupo:                 $($grupo.DisplayName)" -ForegroundColor Cyan
        Write-Host "Dispositivos no grupo: $($nomes.Count)"
        Write-Host "Encontrados no SCCM:   $($r.Ids.Count)"
        Write-Host "Não encontrados:       $($r.NaoEncontrados.Count)"

        if (-not $r.Ids) {
            Write-Host "Nada para criar: nenhum dispositivo do grupo existe no SCCM." -ForegroundColor Yellow
            Export-NaoEncontrados -Config $config -Nome $grupo.DisplayName -Lista $r.NaoEncontrados
            continue
        }

        if (Read-SimNao "`nCriar/atualizar collection com esses dispositivos?") {
            $nome     = Read-ComPadrao "Nome da collection" $grupo.DisplayName
            $limiting = Read-ComPadrao "Limiting collection" $config.LimitingPadrao
            $pasta    = Read-ComPadrao "Pasta em Device Collections (- = raiz)" $config.PastaPadrao
            if ($pasta -eq "-") { $pasta = "" }
            $pastaTexto = if ($pasta) { "Device Collections\$pasta" } else { "Device Collections (raiz)" }

            Write-Host "`nResumo:" -ForegroundColor Cyan
            Write-Host "  Collection:   $nome"
            Write-Host "  Limiting:     $limiting"
            Write-Host "  Pasta:        $pastaTexto"
            Write-Host "  Dispositivos: $($r.Ids.Count)"

            if (Read-SimNao "Confirmar?") {
                Set-Location "$($config.SiteCode):"
                try {
                    Sync-CMCollection -Config $config -Nome $nome -Limiting $limiting -Pasta $pasta -Ids $r.Ids
                } finally {
                    Set-Location $localOriginal
                }
                Export-NaoEncontrados -Config $config -Nome $nome -Lista $r.NaoEncontrados
            }
        }
    } while (Read-SimNao "`nImportar outro grupo?")
}
finally {
    Set-Location $localOriginal
}
