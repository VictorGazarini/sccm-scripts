<#
.SYNOPSIS
  Cria (ou atualiza) uma Device Collection no SCCM com os dispositivos de um grupo do Entra ID.

.DESCRIPTION
  1. Lê os membros do grupo via Microsoft Graph (transitivo: inclui grupos aninhados,
     do mesmo jeito que as atribuições do Intune avaliam).
  2. Faz UMA query no SMS Provider e casa os nomes com os ResourceIds do SCCM.
  3. Cria a collection (se não existir) e adiciona regras diretas em lotes.
     Rodar de novo adiciona só os dispositivos novos.
  4. Gera um CSV com os nomes do grupo que não foram encontrados no SCCM.

.EXAMPLE
  .\Import-EntraGroupToCMCollection.ps1 -CollectionName "Intune - Deploy AppX" -SiteCode "ABC"
  # sem -GroupName: pede um trecho do nome e abre uma janela para escolher o grupo

.EXAMPLE
  .\Import-EntraGroupToCMCollection.ps1 -GroupName "NOME-DO-GRUPO" -CollectionName "Intune - Deploy AppX" -SiteCode "ABC" -FolderPath "Intune\Deploys"
  # nome exato do grupo e collection criada em Device Collections\Intune\Deploys

.NOTES
  Requisitos: módulo Microsoft.Graph (Get-MgGroupTransitiveMemberAsDevice, v2+),
  console do SCCM instalado e permissão no RBAC para criar collections.
  Use como limiting a collection do seu escopo, não All Systems.
#>
[CmdletBinding()]
param(
    [string]$GroupName,                                   # opcional: sem ele, abre a selecao
    [Parameter(Mandatory)][string]$CollectionName,
    [Parameter(Mandatory)][string]$SiteCode,
    [string]$LimitingCollectionName = "All Workstations",
    [string]$FolderPath,                                  # ex.: "Intune\Deploys" (vazio = raiz)
    [string]$ProviderMachine = $env:COMPUTERNAME,
    [int]$BatchSize = 500,
    [string]$ReportFolder = "C:\temp"
)

# 1. Membros do grupo via Graph (transitivo = inclui aninhados)
Connect-MgGraph -Scopes "GroupMember.Read.All","Device.Read.All" -NoWelcome

if ($GroupName) {
    $group = Get-MgGroup -Filter "displayName eq '$GroupName'" -ConsistencyLevel eventual
    if (-not $group) { throw "Grupo '$GroupName' nao encontrado." }
    if (@($group).Count -gt 1) { throw "Mais de um grupo com esse nome. Ajuste o nome." }
} else {
    $termo = Read-Host "Trecho do nome do grupo"
    $grupos = Get-MgGroup -Search "`"displayName:$termo`"" -ConsistencyLevel eventual -All `
        -Property "id,displayName,description,membershipRule" |
        Sort-Object DisplayName
    if (-not $grupos) { throw "Nenhum grupo encontrado com '$termo'." }
    $group = $grupos |
        Select-Object DisplayName, Description,
            @{ n = "Tipo"; e = { if ($_.MembershipRule) { "Dinamico" } else { "Atribuido" } } }, Id |
        Out-GridView -Title "Escolha o grupo e clique OK" -OutputMode Single
    if (-not $group) { throw "Nenhum grupo selecionado." }
}
Write-Output "Grupo: $($group.DisplayName)"

$members = Get-MgGroupTransitiveMemberAsDevice -GroupId $group.Id -All -Property "displayName"
$names = $members | ForEach-Object { "$($_.DisplayName)".Trim() } |
    Where-Object { $_ } | Sort-Object -Unique
Write-Output "Dispositivos no grupo: $($names.Count)"

# 2. Uma query so no SMS Provider -> hashtable Nome -> ResourceIds
Import-Module "$($env:SMS_ADMIN_UI_PATH)\..\ConfigurationManager.psd1"
$res = Get-CimInstance -ComputerName $ProviderMachine `
    -Namespace "root\sms\site_$SiteCode" `
    -Query "SELECT ResourceId, Name, Obsolete FROM SMS_R_System"
$map = @{}
foreach ($r in $res) {
    if ($r.Obsolete -eq 1 -or -not $r.Name) { continue }
    if (-not $map.ContainsKey($r.Name)) { $map[$r.Name] = @() }
    $map[$r.Name] += $r.ResourceId
}

$ids = @(); $notFound = @()
foreach ($n in $names) {
    if ($map.ContainsKey($n)) { $ids += $map[$n] } else { $notFound += $n }
}
Write-Output "Encontrados no SCCM: $($ids.Count) | Nao encontrados: $($notFound.Count)"

Push-Location "$($SiteCode):"
try {
    # 3. Cria a collection se nao existir
    $col = Get-CMDeviceCollection -Name $CollectionName
    if (-not $col) {
        $col = New-CMDeviceCollection -Name $CollectionName `
            -LimitingCollectionName $LimitingCollectionName -RefreshType Manual
        Write-Output "Collection criada: $($col.CollectionID)"

        # Move para a pasta (cria as subpastas que faltarem)
        if ($FolderPath) {
            $atual = "$($SiteCode):\DeviceCollection"
            foreach ($parte in ($FolderPath.Trim('\') -split '\\')) {
                if (-not (Test-Path "$atual\$parte")) {
                    New-Item -Path $atual -Name $parte -ItemType Folder | Out-Null
                    Write-Output "Pasta criada: $atual\$parte"
                }
                $atual = "$atual\$parte"
            }
            Move-CMObject -FolderPath $atual -InputObject $col
            Write-Output "Collection movida para: $atual"
        }
    }

    # 4. Ignora quem ja e regra direta
    $existing = @(Get-CMDeviceCollectionDirectMembershipRule -CollectionId $col.CollectionID |
        Select-Object -ExpandProperty ResourceId)
    $toAdd = @($ids | Where-Object { $existing -notcontains $_ } | Sort-Object -Unique)

    # 5. Adiciona em lotes
    for ($i = 0; $i -lt $toAdd.Count; $i += $BatchSize) {
        $batch = $toAdd[$i..([Math]::Min($i + $BatchSize, $toAdd.Count) - 1)]
        try {
            Add-CMDeviceCollectionDirectMembershipRule -CollectionId $col.CollectionID -ResourceId $batch
            Write-Output "Lote $([int]($i / $BatchSize) + 1): $($batch.Count) adicionados"
        } catch {
            Write-Warning "Falha no lote iniciando em $i : $($_.Exception.Message)"
        }
    }
    Invoke-CMCollectionUpdate -CollectionId $col.CollectionID
}
finally { Pop-Location }

# 6. Relatorio dos nao encontrados
if ($notFound.Count) {
    if (-not (Test-Path $ReportFolder)) { New-Item -ItemType Directory -Path $ReportFolder | Out-Null }
    $out = Join-Path $ReportFolder "NaoEncontrados_$($CollectionName -replace '[\\/:*?""<>|]','_').csv"
    $notFound | ForEach-Object { [pscustomobject]@{ Name = $_ } } |
        Export-Csv $out -NoTypeInformation -Encoding UTF8
    Write-Output "Lista de nao encontrados: $out"
}
