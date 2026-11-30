# Qualidade de dados

Resultado das verificações automáticas do notebook `02_qualidade`, rodado em 09/11/2026 sobre a camada bronze (extração do ERP até 30/09/2026). O histórico completo de execuções fica na tabela `workspace.silver.qualidade_resultado`.

**Severidade:** **ERRO** viola uma regra do negócio, e o registro é excluído da silver. **AVISO** não é erro, mas exige tratamento nas métricas. **INFO** é um fato da base que vale registrar.

## Resumo

- **Erros são raros.** Só 249 movimentações de estoque (0,01%) foram descartadas por falta de produto, data fora do período ou quantidade inválida. Não há chaves órfãs de produto.
- **Há ruptura real nos dados.** 4,48% dos itens de venda confirmados foram entregues em quantidade menor que a pedida. Isso confirma o problema de negócio e serve de alvo para o modelo.
- **O fuso horário importa.** 6,32% dos pedidos de venda mudam de dia ao converter de UTC para o horário de Belém.
- **A conciliação de saldo diverge.** Em 52,6% das combinações produto × local, a soma das movimentações concluídas não bate com o `stock_quant`. A investigação está na seção abaixo. O painel usa o `stock_quant` como saldo oficial, como orienta o dicionário de dados, e marca os produtos com divergência.

## Resultados

| Verificação | Tabela | Severidade | Afetadas | Total | % | Tratamento |
|---|---|---|---:|---:|---:|---|
| Movimento sem produto | stock_move | ERRO | 90 | 1.718.091 | 0,01 | Excluído da silver |
| Movimento concluído com data fora de 30/12/2022–30/09/2026 | stock_move | ERRO | 88 | 1.626.311 | 0,01 | Excluído da silver |
| Movimento concluído com quantidade ≤ 0 ou nula | stock_move | ERRO | 71 | 1.626.311 | 0,00 | Excluído da silver |
| Movimento com produto inexistente em product_product | stock_move | ERRO | 0 | 1.718.091 | 0,00 | — |
| Item de venda (mercadoria) sem produto | sale_order_line | ERRO | 0 | 1.565.341 | 0,00 | — |
| Item com quantidade entregue menor que a pedida (possível ruptura) | sale_order_line | AVISO | 66.871 | 1.492.033 | 4,48 | Mantido em `qtd_nao_entregue` |
| Pedido de venda que muda de dia ao converter de UTC para Belém | sale_order | AVISO | 15.671 | 248.073 | 6,32 | Datas convertidas para America/Belem |
| Produto × local com saldo dos movimentos ≠ stock_quant | stock_quant | AVISO | 1.099 | 2.089 | 52,61 | Painel usa stock_quant como saldo oficial |
| Cliente cadastrado mais de uma vez (mesmo CPF/CNPJ) | res_partner | AVISO | 101 | 9.019 | 1,12 | Unificado em `parceiro_unificado_id` |
| Movimento em unidade diferente da unidade do produto | stock_move | AVISO | 0 | 1.718.001 | 0,00 | Conversão aplicada por segurança |
| Item de compra com recebido maior que o pedido | purchase_order_line | AVISO | 0 | 145.997 | 0,00 | — |
| Produto com nome sem tradução pt_BR | product_template | AVISO | 0 | 669 | 0,00 | — |
| Documento com tamanho inválido (nem CPF nem CNPJ) | res_partner | AVISO | 0 | 9.767 | 0,00 | — |
| Movimento sem warehouse_id preenchido | stock_move | INFO | 210.147 | 1.718.091 | 12,23 | CD obtido pelo local interno |
| Movimento não concluído (não altera estoque) | stock_move | INFO | 91.780 | 1.718.091 | 5,34 | Excluído da silver |
| Item de mercadoria com preço zero (bonificação) | sale_order_line | INFO | 2.963 | 1.565.341 | 0,19 | Mantido, `eh_bonificacao = true` |
| Pedido de venda que é cotação (draft/sent) | sale_order | INFO | 2.692 | 248.073 | 1,09 | Excluído da silver |
| Linha de observação (line_note) | sale_order_line | INFO | 2.476 | 1.565.341 | 0,16 | Excluída da silver |
| Pedido de compra que é cotação (draft/sent) | purchase_order | INFO | 533 | 54.246 | 0,98 | Excluído da silver |
| Produto estocável sem regra de reposição | stock_warehouse_orderpoint | INFO | 2 | 623 | 0,32 | Risco calculado pela cobertura |
| Telefone fora do padrão (DDD + 8 ou 9 dígitos) | res_partner | INFO | 1 | 9.738 | 0,01 | Telefone não vai para a silver (LGPD) |

## Investigação da conciliação de saldo

Notebooks `02b_diagnostico_conciliacao`, `02c_diagnostico_conciliacao_causa` e `02d_diagnostico_troca_produto`.

**O que foi observado**
- 883 combinações produto × local batem exatamente. Em 824 o `stock_quant` é maior que a soma dos movimentos (mediana de 25 unidades), e em 212 é menor (mediana de 83, máximo de 3.568).
- 515 dos 665 produtos divergem mesmo somando todos os locais, mas o total geral quase zera (−213 unidades sobre cerca de 68 mil unidades de diferença absoluta).
- Há produtos com saldo negativo pelos movimentos (ex.: Leite Condensado Nutrivale em BEL, −321), o que é fisicamente impossível.

**Causas descartadas**

| Hipótese | Teste | Resultado |
|---|---|---|
| Transferências entre CDs ou locais de trânsito mal interpretados | Pares de tipo de local nos movimentos concluídos | Só existem compra, venda, devolução de cliente e ajustes. Não há transferência nem trânsito |
| Quantidade realizada × demandada | Saldo com `quantity` e com `product_uom_qty` | Idênticos em todos os movimentos (1.095 divergências nos dois casos) |
| Filtros da silver | Saldo calculado direto da bronze, sem filtros | 1.095 divergências, contra 1.099 com a silver |
| `stock_quant` usando o id do modelo no lugar da variante | Conciliação lendo `product_id` como `product_tmpl_id` | Piora: 2.258 divergências |
| Saldos trocados entre produtos | Busca de outro produto com o mesmo saldo no mesmo local | Só coincidências de valores pequenos, sem padrão de ids |

**Conclusão e decisão**

A divergência não vem do nosso pipeline. O histórico de movimentações do ERP não explica o saldo registrado no `stock_quant`, um problema típico de estoque real (perdas, contagens e lançamentos não registrados como movimento). Como o histórico gera saldos negativos impossíveis, ele também não é confiável como fonte do saldo atual.

- O saldo oficial é o `stock_quant`, como orienta o dicionário de dados.
- A tabela `gold.risco_ruptura` traz `estoque_pelos_movimentos`, `diferenca_saldo_movimentos` e `saldo_diverge_dos_movimentos`, para que o painel e o Genie mostrem quando a classificação de um produto deve ser lida com cautela.

## Saldo de compras com recebimento encerrado

4.449 itens de compra (cerca de 380 mil unidades) têm quantidade recebida menor que a pedida, mas o pedido está com `receipt_status = full`: o ERP considera o recebimento encerrado e a sobra não será entregue. Todos os itens com mais de 90 dias de atraso estavam nesse grupo.

Contar essa sobra como "em aberto" inflava os atrasos (4.763 itens, contra 314 reais) e as chegadas previstas, o que subestimava o risco de ruptura. A silver zera `qtd_em_aberto` desses itens e guarda a sobra em `qtd_nao_entregue_encerrada`. Com a correção, os produtos em risco ALTO passaram de 255 para 397.

## Regras garantidas na silver

Depois da limpeza, estas regras ficam gravadas como restrições nas tabelas Delta. Uma recarga com dados inválidos falha em vez de passar despercebida.

- `movimento_estoque.produto_id` não nulo
- `movimento_estoque.quantidade > 0`
- `movimento_estoque.data_movimento` entre 30/12/2022 e 30/09/2026
- `item_venda.produto_id` e `item_compra.produto_id` não nulos
