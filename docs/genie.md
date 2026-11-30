# Assistente de Ruptura de Estoque (Genie)

Espaço Genie sobre a camada gold. Responde em linguagem natural a perguntas sobre risco de ruptura, estoque, compras em aberto e desempenho de fornecedores.

**Tabelas:** `workspace.gold.risco_ruptura`, `workspace.gold.compra_em_aberto`, `workspace.gold.desempenho_fornecedor`, `workspace.gold.venda_semanal`
**Warehouse:** Serverless Starter Warehouse

## Descrição

Responde perguntas sobre risco de ruptura, estoque, compras em aberto e desempenho de fornecedores da Distribuidora Igarapé, com dados até 30/09/2026.

## Perguntas sugeridas

- Quais produtos estão com risco de ruptura essa semana?
- Qual fornecedor tem mais pedidos de compra em atraso?
- Por que o produto Feijão Carioca Tipo 1 Primeira Mesa 1kg está classificado como risco alto?

## Instruções

```
Responda sempre em português.

Os dados vão até a data de corte 30/09/2026. "Hoje", "agora" e "atual" significam 30/09/2026. "Esta semana" significa de 30/09/2026 até 07/10/2026. "Próximas semanas" significa os próximos 14 dias.

CD significa centro de distribuição: BEL (Belém), CAS (Castanhal), MAB (Marabá) e STM (Santarém).

Na tabela risco_ruptura, cada linha é um produto em um CD. Níveis de risco:
- ALTO: já está sem estoque ou vai faltar nos próximos 14 dias.
- MÉDIO: ao fim de 14 dias o estoque não cobre o prazo de entrega do fornecedor, ou depende de compra atrasada.
- BAIXO: estoque suficiente.
- ESTOQUE PARADO: sem vendas em 90 dias, mas com estoque.
- FORA DO MIX: o produto não é vendido naquele CD. Ignore esse nível, a menos que a pergunta peça.

Para explicar por que um produto tem determinado risco, use a coluna motivo_risco e mostre também estoque_disponivel, demanda_diaria, dias_de_cobertura e qtd_chegando_no_horizonte.

"Em ruptura" ou "sem estoque" significa em_ruptura_agora = true.

Para contar produtos "já sem estoque" ou "em ruptura agora", use somente em_ruptura_agora = true. Não use data_estimada_ruptura para isso: ela também inclui produtos que ainda têm estoque para menos de um dia.

Ao destacar produtos críticos, ordene por demanda_diaria decrescente e priorize os que não têm compra chegando (qtd_chegando_no_horizonte = 0).

Quando o usuário citar um produto pelo nome, busque com ILIKE e '%' em produto_nome, porque os nomes são longos.

Se saldo_diverge_dos_movimentos for true, avise que o saldo do ERP não bate com o histórico de movimentações e que a classificação deve ser lida com cautela.

Pedidos de compra atrasados são os que têm esta_atrasado = true na tabela compra_em_aberto. Para ranking de fornecedores, use desempenho_fornecedor.

A coluna fonte_demanda indica se a demanda_diaria veio da previsão do modelo de ML (PREVISÃO DO MODELO) ou da média histórica (MÉDIA HISTÓRICA). Ao explicar o risco de um produto, informe a fonte da demanda.
```

## Consultas de exemplo

**Quais produtos estão com risco de ruptura essa semana?**

```sql
SELECT produto_nome, cd_codigo, categoria_nome, fornecedor_nome,
       estoque_disponivel, dias_de_cobertura, data_estimada_ruptura,
       qtd_chegando_no_horizonte, motivo_risco
FROM workspace.gold.risco_ruptura
WHERE nivel_risco = 'ALTO'
  AND (em_ruptura_agora OR data_estimada_ruptura <= date_add(data_corte, 7))
ORDER BY dias_de_cobertura
```

**Quais categorias têm mais produtos com risco de ruptura essa semana?**

```sql
SELECT categoria_nome,
       COUNT(*)                    AS produtos_em_risco,
       COUNT_IF(em_ruptura_agora)  AS ja_sem_estoque
FROM workspace.gold.risco_ruptura
WHERE nivel_risco = 'ALTO'
  AND (em_ruptura_agora OR data_estimada_ruptura <= date_add(data_corte, 7))
GROUP BY categoria_nome
ORDER BY produtos_em_risco DESC
```

**Qual fornecedor tem mais pedidos de compra em atraso?**

```sql
SELECT fornecedor_nome, qtd_pedidos_em_atraso, qtd_unidades_atrasadas,
       atraso_medio_dias, pct_itens_entregues_com_atraso
FROM workspace.gold.desempenho_fornecedor
WHERE qtd_pedidos_em_atraso > 0
ORDER BY qtd_pedidos_em_atraso DESC, qtd_unidades_atrasadas DESC
LIMIT 10
```

**Por que o produto X está classificado como risco alto?**

```sql
SELECT produto_nome, cd_codigo, nivel_risco, motivo_risco,
       estoque_disponivel, demanda_diaria, fonte_demanda, dias_de_cobertura,
       qtd_chegando_no_horizonte, qtd_compra_atrasada, prazo_entrega_dias,
       saldo_diverge_dos_movimentos
FROM workspace.gold.risco_ruptura
WHERE produto_nome ILIKE '%' || :nome_produto || '%'
  AND nivel_risco <> 'FORA DO MIX'
ORDER BY ordem_risco
```

## Validação

As respostas às perguntas sugeridas foram conferidas contra a camada gold e o dashboard (30/11/2026):

| Pergunta | Resultado esperado | Ajuste necessário |
|---|---|---|
| Risco de ruptura essa semana | 268 produtos ALTO, 164 já sem estoque | Contava 169 sem estoque; corrigido com a instrução sobre `em_ruptura_agora` |
| Categorias com mais risco essa semana | Polpas de Frutas (41) no topo | Contagem variava entre respostas; corrigido com consulta de exemplo |
| Fornecedor com mais pedidos em atraso | Beneficiadora de Castanha Mendes Ltda., 9 pedidos | Chamava unidades de "itens"; corrigido renomeando a coluna na gold |
| Por que o Feijão Carioca está em risco alto | ALTO em BEL (sem estoque, sem compra chegando); demanda de ~293/dia pela previsão do modelo | Nenhum; após a integração do modelo, passou a citar a fonte da demanda |
