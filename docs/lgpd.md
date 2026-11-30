# LGPD

A base do desafio é fictícia, mas simula dados pessoais de clientes, contatos e usuários do ERP. O projeto os trata como se fossem reais.

## Dados pessoais na origem

| Tabela | Campos com dado pessoal |
|---|---|
| `res_partner` | `name` (de pessoas físicas e contatos), `vat` (CPF), `email`, `phone`, `street`, `street2`, `zip`, `function` |
| `res_users` | `login` (e-mail) |

Razão social e CNPJ de empresas não são dados pessoais, mas o documento recebe o mesmo tratamento por simplicidade.

## Tratamento por camada

| Camada | Dados pessoais | Tratamento |
|---|---|---|
| Bronze | Sim, brutos | Cópia fiel da origem, mantida para reprocessamento e auditoria. Acesso restrito a quem mantém o pipeline. |
| Silver | Não | `parceiro_nome` de pessoa física vira "Pessoa #id"; o documento vira hash SHA-256 (`documento_hash`), que ainda permite unificar cadastros duplicados; e-mail, telefone, endereço, CEP e cargo não passam para a silver; o login de `res_users` é removido. |
| Gold | Não | Só agregados e nomes de empresas (fornecedores). |
| Dashboard e Genie | Não | Usam apenas tabelas gold. O dashboard é publicado com as permissões do autor, então quem o visualiza não precisa de acesso às tabelas. |

## Controle de acesso

O workspace do projeto tem um único usuário, então os papéis abaixo não puderam ser aplicados com grupos reais. Num ambiente com mais pessoas, o acesso seria concedido assim:

| Papel | Acesso |
|---|---|
| Engenharia de dados (`engenharia_dados`) | Leitura e escrita em bronze, silver e gold |
| Analistas (`analistas`) | Leitura em silver e gold; nenhum acesso à bronze |
| Gestores | Apenas o dashboard publicado e o Genie |

```sql
-- Bronze: só engenharia de dados
GRANT USE SCHEMA, SELECT, MODIFY ON SCHEMA workspace.bronze TO `engenharia_dados`;

-- Silver e gold: engenharia escreve, analistas leem
GRANT USE SCHEMA, SELECT, MODIFY ON SCHEMA workspace.silver TO `engenharia_dados`;
GRANT USE SCHEMA, SELECT, MODIFY ON SCHEMA workspace.gold   TO `engenharia_dados`;
GRANT USE SCHEMA, SELECT         ON SCHEMA workspace.silver TO `analistas`;
GRANT USE SCHEMA, SELECT         ON SCHEMA workspace.gold   TO `analistas`;
```

Os gestores recebem acesso ao dashboard e ao espaço Genie pelo botão **Share** de cada um, sem permissão nas tabelas.

## Responsabilidade

- Nenhum dado, nem os arquivos parquet originais, é versionado neste repositório; ele contém apenas código e documentação.
- Os prints da documentação mostram apenas dados agregados e nomes de empresas.
- Qualquer nova tabela ou relatório que use `res_partner` ou `res_users` deve partir da silver, nunca da bronze.
