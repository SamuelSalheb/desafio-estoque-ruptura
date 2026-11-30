# Giro de Estoque e Ruptura

Painel de risco de ruptura de estoque e assistente de consulta em linguagem natural para a Distribuidora Igarapé, construído no Databricks (Free Edition) a partir dos dados do ERP.

Projeto do Desafio dti digital × Databricks, CESUPA 2026.2. A base é a extração fictícia de um ERP Odoo 19, com dados de janeiro de 2023 a 30/09/2026, quatro centros de distribuição (Belém, Castanhal, Marabá e Santarém) e cerca de 620 produtos estocáveis.

## Resultados

Na data de corte (30/09/2026):

| Indicador | Valor |
|---|---:|
| Produto × CD em risco alto de ruptura nos próximos 14 dias | 397 |
| Produto × CD já sem estoque disponível | 164 |
| Itens de compra com chegada prevista vencida | 314 |
| Valor em estoque parado (sem vendas em 90 dias) | R$ 136,83 mil |

- **Demanda não atendida:** cerca de 4% da quantidade pedida, estável desde 2023, com pico em dezembro de cada ano.
- **Previsão de demanda:** o modelo do AutoML (Prophet) erra cerca de 16% menos que a média histórica usada inicialmente, e passou a alimentar o cálculo de risco dos 100 produtos × CD de maior volume.
- **Qualidade de dados:** a investigação encontrou duas falhas da base de origem que distorciam os números: saldo de estoque que não bate com o histórico de movimentações, e 4.449 itens de compra com sobra encerrada contados como "em aberto" (os atrasos caíram de 4.763 para 314 após o tratamento).

## Arquitetura

```mermaid
flowchart LR
    A[Arquivos parquet do ERP<br/>volume bruto] --> B[Bronze<br/>21 tabelas brutas]
    B --> C[Silver<br/>limpeza, fuso, LGPD]
    C --> D[Gold<br/>risco, compras, fornecedores, vendas]
    D --> E[Dashboard AI/BI]
    D --> F[Genie]
    D --> G[AutoML Forecasting]
    G --> H[gold.ml_previsao_demanda]
    H --> D
```

| Camada | Schema | Conteúdo |
|---|---|---|
| Bronze | `workspace.bronze` | Cópia fiel das 21 tabelas do ERP, com arquivo de origem e momento da carga |
| Silver | `workspace.silver` | Dados limpos e tipados: datas em horário de Belém, cotações e serviços removidos, movimentos com sinal, dados pessoais mascarados |
| Gold | `workspace.gold` | Tabelas analíticas descritas no catálogo, prontas para o painel, o Genie e o modelo |

A linhagem entre as camadas é registrada automaticamente pelo Unity Catalog e pode ser vista na aba **Lineage** de cada tabela no Catalog Explorer.

## Estrutura do repositório

| Arquivo | O que faz |
|---|---|
| `00_exploracao` | Cria o schema e o volume dos dados brutos; consultas iniciais de exploração |
| `00_bronze_carga` | Carrega os parquet do volume para a camada bronze |
| `01_silver` | Constrói a camada silver e as restrições de qualidade |
| `02_qualidade` | Executa as verificações de qualidade e grava o histórico em `silver.qualidade_resultado` |
| `02b`, `02c`, `02d` | Investigação da divergência entre saldo do ERP e movimentações |
| `03_gold` | Constrói a camada gold, incluindo a regra de risco |
| `03b_calibracao_risco` | Comparação de critérios para o nível de risco MÉDIO |
| `04_ml_dataset` | Base de treino do modelo de previsão |
| `04b_ml_avaliacao` | Comparação do modelo com previsões simples |
| `04c_ml_previsao` | Gera e grava a previsão de demanda com o modelo registrado |
| `Risco de Ruptura de Estoque.lvdash.json` | Definição do dashboard |
| `docs/` | Documentação de qualidade de dados, LGPD, Genie e modelo |

## Como executar

1. Em um workspace Databricks, crie o volume `workspace.desafio_estoque.bruto` e descompacte nele os arquivos do desafio (pastas `cadastros`, `compras`, `estoque`, `vendas` e `financeiro`).
2. Rode os notebooks na ordem: `00_bronze_carga` → `01_silver` → `02_qualidade` → `03_gold`, com compute Serverless.
3. Para a previsão: rode `04_ml_dataset`, treine o modelo em **Experiments → Forecasting** (configuração em [docs/ml.md](docs/ml.md)) e rode `04c_ml_previsao` no ambiente serverless v2. Depois, rode `03_gold` de novo para o risco usar a previsão.
4. Importe o dashboard e configure o Genie conforme [docs/genie.md](docs/genie.md).

Os notebooks de investigação (`02b` a `02d`, `03b` e `04b`) registram como as decisões foram tomadas e não fazem parte da execução normal.

## Principais decisões

- **Datas:** o ERP grava em UTC; tudo é convertido para o horário de Belém, porque 6,3% dos pedidos mudam de dia.
- **Vendas e compras:** só pedidos confirmados; cotações, linhas de observação e serviços (frete) ficam de fora.
- **Movimentações de estoque:** o sinal e o tipo (compra, venda, devolução, ajuste) vêm da natureza dos locais de origem e destino, porque o ERP grava as quantidades sem sinal.
- **Saldo oficial:** o `stock_quant`. Ele diverge do histórico de movimentações em cerca de metade dos produtos × local; a causa foi investigada e está na base de origem. Os produtos afetados ficam sinalizados no painel e no Genie.
- **Compras com recebimento encerrado:** a sobra não entregue de pedidos marcados como recebidos não conta como compra a caminho.
- **Regra de risco:** horizonte de 14 dias; ALTO quando o produto já está sem estoque ou falta no horizonte; MÉDIO quando, ao fim do horizonte, o estoque não cobre o prazo de entrega do fornecedor. O critério do MÉDIO foi calibrado no `03b` (55% dos produtos em MÉDIO na primeira versão; 24% na versão final).
- **Demanda:** previsão do modelo nas 100 séries de maior volume; nas demais, o maior ritmo entre os últimos 30 e 90 dias.

## Dashboard

Filtros por CD, categoria, fornecedor e nível de risco; indicadores; tabela de produtos em risco com o motivo da classificação; risco por CD e por categoria; fornecedores com mais pedidos atrasados; e taxa mensal de demanda não atendida.

## Assistente em linguagem natural (Genie)

O espaço **Assistente de Ruptura de Estoque** responde perguntas como "Quais produtos estão com risco de ruptura essa semana?", "Qual fornecedor tem mais pedidos de compra em atraso?" e "Por que o produto X está classificado como risco alto?". As respostas foram conferidas contra a camada gold e o dashboard; instruções, consultas de exemplo e validação estão em [docs/genie.md](docs/genie.md).

## Documentação

- [Qualidade de dados](docs/qualidade_dados.md): verificações, achados e decisões
- [LGPD](docs/lgpd.md): dados pessoais, mascaramento e controle de acesso
- [Genie](docs/genie.md): configuração e validação do assistente
- [Previsão de demanda](docs/ml.md): dados, treino, avaliação e uso do modelo

## Limitações

- A previsão cobre só os 100 produtos × CD de maior volume, para caber no tempo e na cota do Free Edition.
- A demanda semanal oscila muito; o modelo acerta o nível, mas não a oscilação de semana a semana.
- A inferência do modelo depende de um ambiente específico (serverless v2, Python 3.11), descrito em [docs/ml.md](docs/ml.md).
- O workspace é de usuário único; o controle de acesso por papéis está descrito em [docs/lgpd.md](docs/lgpd.md), mas não pôde ser aplicado com grupos reais.
