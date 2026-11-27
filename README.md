# sccm-scripts

Scripts PowerShell para o Configuration Manager (SCCM / MECM).

## New-QueryCollection.ps1

Cria uma Device Collection com uma regra de query WQL. O script tem três partes:

| Função | O que faz |
|---|---|
| `Get-MinhaQuery` | Onde você cola qualquer WQL |
| `Test-CMQuery` | Só valida a query e mostra quantos e quais dispositivos ela retorna |
| `New-CMQueryCollection` | Cria a collection com refresh periódico e a regra de query |

Por padrão o script **só valida** (`$SomenteValidar = $true`) e não cria nada.

### Requisitos

- Console do SCCM instalado (módulo `ConfigurationManager`)
- Ter conectado no site pelo console ao menos uma vez (cria o drive `ABC:`)
- Permissão no RBAC do SCCM para criar collections

### Uso no PowerShell ISE

1. Abra o `New-QueryCollection.ps1` no ISE.
2. Ajuste `$SiteCode` no bloco `param` e cole sua WQL em `Get-MinhaQuery`.
   Dica: monte a query no Query Designer do console e use **Show Query Language**.
3. Aperte **F5** e confira o resultado da validação.
4. Quando a lista estiver certa, troque `$SomenteValidar` para `$false` e aperte **F5** de novo.

Se a política de execução bloquear o script:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

### Uso pela linha de comando

```powershell
# Só validar
.\New-QueryCollection.ps1 -SiteCode ABC

# Criar
.\New-QueryCollection.ps1 -SiteCode ABC -Nome "TESTE - Minha Query" -SomenteValidar $false
```

### Testar só a validação

```powershell
. .\New-QueryCollection.ps1          # carrega as funções (e já roda uma validação)
Test-CMQuery -Query (Get-MinhaQuery)
Test-CMQuery -Query 'select ... from SMS_R_System where ...'
```

> A validação usa `Invoke-CMWmiQuery`. Se o seu console não tiver esse cmdlet, a validação vai acusar erro mesmo com a query correta.
