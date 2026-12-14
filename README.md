# sccm-scripts

Scripts PowerShell para o Configuration Manager (SCCM / MECM).

## New-QueryCollection.ps1

Cria Device Collections com regra de query WQL a partir de uma **biblioteca de queries**.
Você escolhe a query num menu, o script valida e mostra as máquinas, e só cria se você confirmar.

```
sccm-scripts/
├─ New-QueryCollection.ps1
└─ queries/
   ├─ Notebooks-Win11.wql
   ├─ Por-OU.wql
   └─ Sem-Client.wql
```

### 1. Configurar o site (uma vez)

No topo do script, edite a função `Get-CMSiteConfig`:

```powershell
function Get-CMSiteConfig {
    [pscustomobject]@{
        SiteCode   = "ABC"
        SiteServer = "sccm01.dominio.local"
        LimitingPadrao = "All Systems"
        RefreshDiasPadrao = 1
    }
}
```

### 2. Usar

Abra o script no PowerShell ISE e aperte **F5** (ou rode `.\New-QueryCollection.ps1`).

```
Queries disponíveis:
   1) Notebooks-Win11 - Notebooks (prefixo NB-) com Windows 11 e client ativo
   2) Por-OU - Máquinas de uma OU do AD (inclui sub-OUs)
   3) Sem-Client - Máquinas descobertas que não têm o client instalado
   Q) Sair

Escolha: 1
VÁLIDA: retorna 42 dispositivo(s).
...
Criar collection com essa query? (S/N): s
Nome da collection [NB - Windows 11]:
Limiting collection [All Systems]:
Collection 'NB - Windows 11' criada (ID ABC00123).

Usar outra query? (S/N):
```

Nos campos com `[valor]`, Enter aceita o padrão.

Para pular o menu: `.\New-QueryCollection.ps1 -Query Notebooks-Win11`

### 3. Adicionar uma query nova

Crie um arquivo `.wql` na pasta `queries`. Não precisa editar o script.

```
# Nome: NB - Windows 11
# Descricao: Notebooks com Windows 11
# Limiting: All Systems
# RefreshDias: 1
select SMS_R_SYSTEM.ResourceID,SMS_R_SYSTEM.ResourceType,SMS_R_SYSTEM.Name,
SMS_R_SYSTEM.SMSUniqueIdentifier,SMS_R_SYSTEM.ResourceDomainORWorkgroup,
SMS_R_SYSTEM.Client from SMS_R_System
where SMS_R_System.Name like "NB-%"
```

| Cabeçalho | Obrigatório | Uso |
|---|---|---|
| `# Nome:` | não | Nome sugerido da collection (padrão: nome do arquivo) |
| `# Descricao:` | não | Texto mostrado no menu |
| `# Limiting:` | não | Limiting collection (padrão: `LimitingPadrao`) |
| `# RefreshDias:` | não | Intervalo de refresh (padrão: `RefreshDiasPadrao`) |

Dica: monte a query no Query Designer do console e use **Show Query Language** para copiar a WQL.
Salve os `.wql` em **UTF-8** para os acentos aparecerem certo.

### Requisitos

- Console do SCCM instalado (módulo `ConfigurationManager`)
- Permissão no RBAC do SCCM para criar collections
- Se a política de execução bloquear: `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`

> A validação usa `Invoke-CMWmiQuery`. Se o seu console não tiver esse cmdlet, a validação vai acusar erro mesmo com a query correta.

## Import-EntraGroupToCMCollection.ps1

Cria (ou atualiza) uma Device Collection com os dispositivos de um **grupo do Entra ID**.
Útil para rodar scripts/CMPivot do SCCM exatamente nas máquinas de um deploy do Intune.

```powershell
# Sem -GroupName: pede um trecho do nome e abre uma janela (Out-GridView) para escolher o grupo
.\Import-EntraGroupToCMCollection.ps1 -CollectionName "Intune - Deploy AppX" -SiteCode "ABC" -FolderPath "Intune\Deploys"

# Com o nome exato do grupo
.\Import-EntraGroupToCMCollection.ps1 -GroupName "NOME-DO-GRUPO" -CollectionName "Intune - Deploy AppX" -SiteCode "ABC"
```

- Lê o grupo via Microsoft Graph, incluindo grupos aninhados
- Casa os nomes com o SCCM numa única query e adiciona regras diretas em lotes
- Rodar de novo adiciona só os dispositivos novos
- Gera `C:\temp\NaoEncontrados_<collection>.csv` com o que está no grupo mas não no SCCM

| Parâmetro | Padrão | Uso |
|---|---|---|
| `-GroupName` | (seleção) | Nome exato do grupo; sem ele, abre a janela de escolha |
| `-FolderPath` | raiz | Pasta em Device Collections, ex.: `Intune\Deploys` (cria se não existir) |
| `-LimitingCollectionName` | `All Workstations` | Use a collection do seu escopo |
| `-BatchSize` | `500` | Regras diretas por lote |
| `-ReportFolder` | `C:\temp` | Onde salvar o CSV de não encontrados |

Requisitos: módulo `Microsoft.Graph` (v2+) com consentimento para `GroupMember.Read.All` e `Device.Read.All`, e o console do SCCM.
