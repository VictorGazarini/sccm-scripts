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

### 1. Configurar (uma vez)

No topo do script, edite `Get-CMSiteConfig`:

```powershell
function Get-CMSiteConfig {
    [pscustomobject]@{
        SiteCode       = "ABC"
        SiteServer     = "sccm01.dominio.local"
        LimitingPadrao = "All Workstations"   # use a collection do seu escopo
        PastaPadrao    = "Intune"             # pasta em Device Collections ("" = raiz)
        PastaRelatorio = "C:\temp"
        TamanhoLote    = 500
    }
}
```

### 2. Usar

Abra no PowerShell ISE e aperte **F5** (ou rode `.\Import-EntraGroupToCMCollection.ps1`).

```
Trecho do nome do grupo (Q = sair): win32

Grupos encontrados:
   1) GRP-Win32-AppX-Prod  (atribuído)
   2) GRP-Win32-AppX-Teste  (dinâmico)
   B) Buscar de novo

Escolha: 1

Grupo:                 GRP-Win32-AppX-Prod
Dispositivos no grupo: 11000
Encontrados no SCCM:   10750
Não encontrados:       250

Criar/atualizar collection com esses dispositivos? (S/N): s
Nome da collection [GRP-Win32-AppX-Prod]:
Limiting collection [All Workstations]:
Pasta em Device Collections (- = raiz) [Intune]: Intune\Deploys

Resumo:
  Collection:   GRP-Win32-AppX-Prod
  Limiting:     All Workstations
  Pasta:        Device Collections\Intune\Deploys
  Dispositivos: 10750
Confirmar? (S/N): s
```

Nos campos com `[valor]`, Enter aceita o padrão.

- Membros lidos de forma transitiva (inclui grupos aninhados, como o Intune)
- Regras diretas adicionadas em lotes; se a collection já existe, adiciona só os novos
- Pastas que não existem são criadas
- Gera `NaoEncontrados_<collection>.csv` com o que está no grupo mas não no SCCM

### Requisitos

- Módulo `Microsoft.Graph` (v2+) com consentimento para `GroupMember.Read.All` e `Device.Read.All`
- Console do SCCM e permissão no RBAC para criar collections

## New-LocalAdminUser.ps1

Cria um **usuário local** e o coloca no grupo de administradores da máquina.

### 1. Declarar o nome e a senha

No topo do script, edite a função `Get-AdminLocalConfig`:

```powershell
function Get-AdminLocalConfig {
    [pscustomobject]@{
        Usuario          = 'suporte.local'
        Senha            = 'SuaSenhaAqui'
        NomeCompleto     = 'Administrador local'
        Descricao        = 'Conta de administrador local (TI)'
        SenhaNuncaExpira = $true
    }
}
```

> Preencha a senha só na cópia que você vai usar. **Não faça commit do arquivo com a senha.**

### 2. Usar

Como administrador:

```powershell
.\New-LocalAdminUser.ps1
.\New-LocalAdminUser.ps1 -Usuario 'suporte.local' -Senha 'SuaSenhaAqui'   # sem editar o arquivo
.\New-LocalAdminUser.ps1 -AtualizarSenha                                  # troca a senha se o usuário já existir
```

Em um pacote do SCCM (roda como SYSTEM):

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File New-LocalAdminUser.ps1
```

- Se o usuário já existir, a senha é mantida e o script só garante o acesso de administrador.
- O grupo é localizado pelo SID, então funciona com Windows em português ou inglês.
- Retorna `0` em sucesso e `1` em erro.

### Segurança

A senha fica em texto puro no script e no conteúdo distribuído pelo SCCM, igual em todas as máquinas.
Para uso permanente, prefira o **Windows LAPS**, que gera uma senha diferente por máquina.
