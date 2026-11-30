-- Databricks notebook source
-- Camada gold: métricas de estoque, compras e risco de ruptura por produto × CD.
-- Data de corte 30/09/2026 · horizonte 14 dias · prazo padrão do fornecedor 7 dias.
-- Demanda: previsão do modelo (gold.ml_previsao_demanda) nas 100 séries de maior volume;
-- nas demais, o maior ritmo entre os últimos 30 e 90 dias.
--
-- Níveis de risco:
--   ALTO ........... sem estoque; ou falta em 14 dias mesmo com as compras previstas;
--                    ou não cobre o prazo do fornecedor e não há compra em aberto
--   MÉDIO .......... ao fim de 14 dias não cobre o prazo do fornecedor;
--                    ou depende de compra atrasada e cobre menos de 14 dias
--   BAIXO .......... demais produtos com demanda
--   ESTOQUE PARADO . sem vendas em 90 dias, com estoque
--   FORA DO MIX .... sem vendas em 90 dias, sem estoque

SET TIME ZONE 'UTC';

CREATE SCHEMA IF NOT EXISTS workspace.gold
COMMENT 'Camada analítica do projeto Giro de Estoque e Ruptura: métricas de estoque, giro, cobertura, compras e risco de ruptura por produto e CD, prontas para dashboard e Genie.';

-- COMMAND ----------

-- Risco de ruptura por produto × CD
CREATE OR REPLACE TABLE workspace.gold.risco_ruptura
COMMENT 'Risco de ruptura (falta de estoque) por produto e centro de distribuição na data de corte 30/09/2026, considerando estoque disponível, demanda recente, pedidos de compra em aberto e prazo de entrega do fornecedor. Uma linha por produto × CD. Use nivel_risco para filtrar e motivo_risco para explicar a classificação.'
AS
WITH
p AS (
  SELECT DATE'2026-09-30' AS data_corte, 14 AS horizonte_dias, 7 AS prazo_padrao_dias
),
base AS (
  SELECT
    pr.produto_id, pr.produto_codigo, pr.produto_nome, pr.categoria_nome, pr.categoria_caminho, pr.marca,
    pr.fornecedor_principal_id                         AS fornecedor_id,
    f.parceiro_nome                                    AS fornecedor_nome,
    pr.prazo_entrega_prometido_dias,
    pr.custo_atual, pr.preco_venda_atual,
    cd.cd_id, cd.cd_codigo, cd.cd_nome
  FROM workspace.silver.produto pr
  CROSS JOIN workspace.silver.centro_distribuicao cd
  LEFT JOIN workspace.silver.parceiro f ON pr.fornecedor_principal_id = f.parceiro_id
  WHERE pr.controla_estoque AND pr.ativo AND cd.ativo
),
estoque AS (
  SELECT produto_id, cd_id,
         SUM(quantidade_fisica)     AS estoque_fisico,
         SUM(quantidade_reservada)  AS estoque_reservado,
         SUM(quantidade_disponivel) AS estoque_disponivel
  FROM workspace.silver.saldo_estoque
  GROUP BY produto_id, cd_id
),
saldo_mov AS (   -- saldo pela soma dos movimentos, para conferência com o stock_quant
  SELECT produto_id, cd_id, SUM(quantidade_sinal) AS estoque_pelos_movimentos
  FROM workspace.silver.movimento_estoque_cd
  GROUP BY produto_id, cd_id
),
demanda AS (
  SELECT v.produto_id, v.cd_id,
         SUM(v.qtd_pedida)                                                              AS qtd_pedida_90d,
         SUM(CASE WHEN v.data_pedido > date_sub(p.data_corte, 30) THEN v.qtd_pedida END) AS qtd_pedida_30d,
         SUM(v.qtd_nao_entregue)                                                        AS qtd_nao_entregue_90d
  FROM workspace.silver.item_venda v CROSS JOIN p
  WHERE v.data_pedido > date_sub(p.data_corte, 90) AND v.data_pedido <= p.data_corte
  GROUP BY v.produto_id, v.cd_id
),
previsao AS (   -- média das 2 primeiras semanas previstas, por dia
  SELECT s.produto_id, cd.cd_id, AVG(pv.qtd_prevista) / 7.0 AS demanda_prevista_diaria
  FROM workspace.gold.ml_previsao_demanda pv
  JOIN (SELECT DISTINCT serie_id, produto_id, cd_codigo FROM workspace.gold.ml_demanda_semanal) s
    ON pv.serie_id = s.serie_id
  JOIN workspace.silver.centro_distribuicao cd ON s.cd_codigo = cd.cd_codigo
  WHERE pv.semana_inicio <= DATE'2026-10-05'
  GROUP BY s.produto_id, cd.cd_id
),
saidas AS (   -- entregas − devoluções em 365 dias (giro)
  SELECT m.produto_id, m.cd_id, -SUM(m.quantidade_sinal) AS saidas_liquidas_365d
  FROM workspace.silver.movimento_estoque_cd m CROSS JOIN p
  WHERE m.tipo_movimento IN ('VENDA_ENTREGUE', 'DEVOLUCAO_CLIENTE')
    AND m.data_movimento > date_sub(p.data_corte, 365) AND m.data_movimento <= p.data_corte
  GROUP BY m.produto_id, m.cd_id
),
compras AS (
  SELECT c.produto_id, c.cd_id,
         SUM(c.qtd_em_aberto)                                                                          AS qtd_compra_em_aberto,
         SUM(CASE WHEN c.data_prevista_chegada <= date_add(p.data_corte, p.horizonte_dias) THEN c.qtd_em_aberto END) AS qtd_chegando_no_horizonte,
         SUM(CASE WHEN c.esta_atrasado THEN c.qtd_em_aberto END)                                       AS qtd_compra_atrasada,
         MIN(CASE WHEN c.data_prevista_chegada > p.data_corte THEN c.data_prevista_chegada END)        AS proxima_chegada_prevista
  FROM workspace.silver.item_compra c CROSS JOIN p
  WHERE c.qtd_em_aberto > 0
  GROUP BY c.produto_id, c.cd_id
),
regra AS (
  SELECT produto_id, cd_id, MAX(estoque_minimo) AS estoque_minimo, MAX(estoque_maximo) AS estoque_maximo
  FROM workspace.silver.regra_reposicao
  GROUP BY produto_id, cd_id
),
calc AS (
  SELECT
    b.*, p.data_corte, p.horizonte_dias,
    COALESCE(b.prazo_entrega_prometido_dias, p.prazo_padrao_dias)            AS prazo_entrega_dias,
    COALESCE(e.estoque_fisico, 0)                                            AS estoque_fisico,
    COALESCE(e.estoque_reservado, 0)                                         AS estoque_reservado,
    COALESCE(e.estoque_disponivel, 0)                                        AS estoque_disponivel,
    COALESCE(d.qtd_pedida_90d, 0)                                            AS qtd_vendida_90d,
    COALESCE(d.qtd_pedida_30d, 0)                                            AS qtd_vendida_30d,
    COALESCE(d.qtd_nao_entregue_90d, 0)                                      AS qtd_nao_entregue_90d,
    COALESCE(d.qtd_pedida_90d, 0) / 90.0                                     AS demanda_media_diaria_90d,
    COALESCE(d.qtd_pedida_30d, 0) / 30.0                                     AS demanda_media_diaria_30d,
    GREATEST(COALESCE(d.qtd_pedida_90d, 0) / 90.0, COALESCE(d.qtd_pedida_30d, 0) / 30.0) AS demanda_historica_diaria,
    pv.demanda_prevista_diaria,
    COALESCE(pv.demanda_prevista_diaria,
             GREATEST(COALESCE(d.qtd_pedida_90d, 0) / 90.0, COALESCE(d.qtd_pedida_30d, 0) / 30.0)) AS demanda_diaria,
    CASE WHEN pv.demanda_prevista_diaria IS NOT NULL THEN 'PREVISÃO DO MODELO' ELSE 'MÉDIA HISTÓRICA' END AS fonte_demanda,
    COALESCE(s.saidas_liquidas_365d, 0)                                      AS saidas_liquidas_365d,
    COALESCE(c.qtd_compra_em_aberto, 0)                                      AS qtd_compra_em_aberto,
    COALESCE(c.qtd_chegando_no_horizonte, 0)                                 AS qtd_chegando_no_horizonte,
    COALESCE(c.qtd_compra_atrasada, 0)                                       AS qtd_compra_atrasada,
    c.proxima_chegada_prevista,
    r.estoque_minimo, r.estoque_maximo,
    COALESCE(sm.estoque_pelos_movimentos, 0)                                 AS estoque_pelos_movimentos
  FROM base b
  CROSS JOIN p
  LEFT JOIN estoque   e  ON b.produto_id = e.produto_id  AND b.cd_id = e.cd_id
  LEFT JOIN demanda   d  ON b.produto_id = d.produto_id  AND b.cd_id = d.cd_id
  LEFT JOIN saidas    s  ON b.produto_id = s.produto_id  AND b.cd_id = s.cd_id
  LEFT JOIN compras   c  ON b.produto_id = c.produto_id  AND b.cd_id = c.cd_id
  LEFT JOIN regra     r  ON b.produto_id = r.produto_id  AND b.cd_id = r.cd_id
  LEFT JOIN saldo_mov sm ON b.produto_id = sm.produto_id AND b.cd_id = sm.cd_id
  LEFT JOIN previsao  pv ON b.produto_id = pv.produto_id AND b.cd_id = pv.cd_id
),
calc2 AS (
  SELECT *,
    CASE WHEN demanda_diaria > 0 THEN estoque_disponivel / demanda_diaria END            AS dias_de_cobertura,
    estoque_disponivel + qtd_chegando_no_horizonte - demanda_diaria * horizonte_dias     AS estoque_projetado_fim_horizonte,
    demanda_diaria * prazo_entrega_dias                                                  AS estoque_necessario_no_prazo,
    CASE WHEN estoque_fisico > 0 THEN saidas_liquidas_365d / estoque_fisico END          AS giro_anual_aprox
  FROM calc
),
classif AS (
  SELECT *,
    CASE
      WHEN demanda_diaria = 0 AND estoque_fisico > 0                        THEN 'ESTOQUE PARADO'
      WHEN demanda_diaria = 0                                               THEN 'FORA DO MIX'
      WHEN estoque_disponivel <= 0                                          THEN 'ALTO'
      WHEN estoque_projetado_fim_horizonte < 0                              THEN 'ALTO'
      WHEN dias_de_cobertura < prazo_entrega_dias AND qtd_compra_em_aberto = 0 THEN 'ALTO'
      WHEN estoque_projetado_fim_horizonte < estoque_necessario_no_prazo    THEN 'MÉDIO'
      WHEN qtd_compra_atrasada > 0 AND dias_de_cobertura < horizonte_dias   THEN 'MÉDIO'
      ELSE 'BAIXO'
    END AS nivel_risco
  FROM calc2
)
SELECT
  produto_id, produto_codigo, produto_nome, categoria_nome, categoria_caminho, marca,
  cd_id, cd_codigo, cd_nome,
  fornecedor_id, fornecedor_nome, prazo_entrega_dias,
  data_corte, horizonte_dias,
  nivel_risco,
  CASE nivel_risco WHEN 'ALTO' THEN 1 WHEN 'MÉDIO' THEN 2 WHEN 'BAIXO' THEN 3
                   WHEN 'ESTOQUE PARADO' THEN 4 ELSE 5 END AS ordem_risco,
  CASE
    WHEN nivel_risco = 'ESTOQUE PARADO' THEN
      concat('Sem vendas confirmadas nos últimos 90 dias neste CD, mas com ', format_string('%.0f', estoque_fisico),
             ' unidades em estoque (', format_string('R$ %.2f', estoque_disponivel * custo_atual), ' parados).')
    WHEN nivel_risco = 'FORA DO MIX' THEN
      'Sem vendas nos últimos 90 dias e sem estoque: o produto não é trabalhado neste CD.'
    WHEN estoque_disponivel <= 0 THEN
      concat('Já está sem estoque disponível no CD (disponível: ', format_string('%.0f', estoque_disponivel),
             ') e a demanda é de ', format_string('%.1f', demanda_diaria), ' por dia.')
    WHEN estoque_projetado_fim_horizonte < 0 THEN
      concat('O estoque disponível (', format_string('%.0f', estoque_disponivel), ') cobre só ',
             format_string('%.1f', dias_de_cobertura), ' dias. Mesmo com ', format_string('%.0f', qtd_chegando_no_horizonte),
             ' unidades de compra previstas, faltam cerca de ', format_string('%.0f', -estoque_projetado_fim_horizonte),
             ' unidades nos próximos ', CAST(horizonte_dias AS STRING), ' dias.')
    WHEN nivel_risco = 'ALTO' THEN
      concat('O estoque cobre ', format_string('%.1f', dias_de_cobertura), ' dias, menos que o prazo de entrega do fornecedor (',
             CAST(prazo_entrega_dias AS STRING), ' dias), e não há pedido de compra em aberto.')
    WHEN estoque_projetado_fim_horizonte < estoque_necessario_no_prazo THEN
      concat('Ao fim de ', CAST(horizonte_dias AS STRING), ' dias o estoque projetado (', format_string('%.0f', estoque_projetado_fim_horizonte),
             ') não cobre o prazo de entrega do fornecedor (', CAST(prazo_entrega_dias AS STRING), ' dias, cerca de ',
             format_string('%.0f', estoque_necessario_no_prazo), ' unidades): é preciso comprar agora.')
    WHEN nivel_risco = 'MÉDIO' THEN
      concat('Depende de compra atrasada: ', format_string('%.0f', qtd_compra_atrasada),
             ' unidades com chegada prevista já vencida, e o estoque cobre só ', format_string('%.1f', dias_de_cobertura), ' dias.')
    ELSE
      concat('Estoque projetado de ', format_string('%.0f', estoque_projetado_fim_horizonte), ' ao fim de ', CAST(horizonte_dias AS STRING),
             ' dias, suficiente para cobrir o prazo de entrega do fornecedor (', CAST(prazo_entrega_dias AS STRING), ' dias).')
  END AS motivo_risco,
  (estoque_disponivel <= 0 AND demanda_diaria > 0)                       AS em_ruptura_agora,
  ROUND(estoque_fisico, 2)                  AS estoque_fisico,
  ROUND(estoque_reservado, 2)               AS estoque_reservado,
  ROUND(estoque_disponivel, 2)              AS estoque_disponivel,
  ROUND(demanda_diaria, 3)                  AS demanda_diaria,
  fonte_demanda,
  ROUND(demanda_historica_diaria, 3)        AS demanda_historica_diaria,
  ROUND(demanda_prevista_diaria, 3)         AS demanda_prevista_diaria,
  ROUND(demanda_media_diaria_30d, 3)        AS demanda_media_diaria_30d,
  ROUND(demanda_media_diaria_90d, 3)        AS demanda_media_diaria_90d,
  ROUND(qtd_vendida_30d, 2)                 AS qtd_vendida_30d,
  ROUND(qtd_vendida_90d, 2)                 AS qtd_vendida_90d,
  ROUND(qtd_nao_entregue_90d, 2)            AS qtd_nao_entregue_90d,
  ROUND(dias_de_cobertura, 1)               AS dias_de_cobertura,
  CASE WHEN demanda_diaria > 0
       THEN date_add(data_corte, CAST(FLOOR(LEAST(dias_de_cobertura, 3650)) AS INT)) END AS data_estimada_ruptura,
  ROUND(giro_anual_aprox, 2)                AS giro_anual_aprox,
  ROUND(qtd_compra_em_aberto, 2)            AS qtd_compra_em_aberto,
  ROUND(qtd_chegando_no_horizonte, 2)       AS qtd_chegando_no_horizonte,
  ROUND(qtd_compra_atrasada, 2)             AS qtd_compra_atrasada,
  proxima_chegada_prevista,
  ROUND(estoque_projetado_fim_horizonte, 2) AS estoque_projetado_fim_horizonte,
  ROUND(estoque_necessario_no_prazo, 2)     AS estoque_necessario_no_prazo,
  estoque_minimo, estoque_maximo,
  ROUND(estoque_disponivel * custo_atual, 2) AS valor_estoque_disponivel,
  ROUND(estoque_pelos_movimentos, 2)        AS estoque_pelos_movimentos,
  ROUND(estoque_pelos_movimentos - estoque_fisico, 2) AS diferenca_saldo_movimentos,
  (ABS(estoque_pelos_movimentos - estoque_fisico) > 0.01) AS saldo_diverge_dos_movimentos
FROM classif;

-- COMMAND ----------

-- Compras em aberto
CREATE OR REPLACE TABLE workspace.gold.compra_em_aberto
COMMENT 'Itens de pedidos de compra confirmados que ainda não foram totalmente recebidos na data de corte 30/09/2026. esta_atrasado = true quando a chegada prevista já passou.'
AS
SELECT
  c.pedido_compra_numero, c.pedido_compra_id, c.item_compra_id,
  c.fornecedor_id, f.parceiro_nome AS fornecedor_nome,
  c.cd_id, cd.cd_codigo, cd.cd_nome,
  c.produto_id, pr.produto_codigo, pr.produto_nome, pr.categoria_nome,
  c.data_pedido, c.data_aprovacao, c.data_prevista_chegada,
  ROUND(c.qtd_pedida, 2)    AS qtd_pedida,
  ROUND(c.qtd_recebida, 2)  AS qtd_recebida,
  ROUND(c.qtd_em_aberto, 2) AS qtd_em_aberto,
  ROUND(c.qtd_em_aberto * c.preco_unitario, 2) AS valor_em_aberto,
  c.esta_atrasado,
  CASE WHEN c.esta_atrasado THEN datediff(DATE'2026-09-30', c.data_prevista_chegada) ELSE 0 END AS dias_em_atraso,
  c.status_recebimento
FROM workspace.silver.item_compra c
LEFT JOIN workspace.silver.parceiro f             ON c.fornecedor_id = f.parceiro_id
LEFT JOIN workspace.silver.centro_distribuicao cd ON c.cd_id = cd.cd_id
LEFT JOIN workspace.silver.produto pr             ON c.produto_id = pr.produto_id
WHERE c.qtd_em_aberto > 0;

-- COMMAND ----------

-- Desempenho de fornecedores
CREATE OR REPLACE TABLE workspace.gold.desempenho_fornecedor
COMMENT 'Um registro por fornecedor: volume comprado, pontualidade (atraso do primeiro recebimento em relação à data prevista), entregas parciais, pedidos atrasados em aberto e contas a pagar em aberto e vencidas na data de corte 30/09/2026.'
AS
WITH recebimento AS (
  SELECT item_compra_id, MIN(data_movimento) AS data_primeiro_recebimento
  FROM workspace.silver.movimento_estoque
  WHERE tipo_movimento = 'COMPRA_RECEBIDA' AND item_compra_id IS NOT NULL
  GROUP BY item_compra_id
),
itens AS (
  SELECT c.*, r.data_primeiro_recebimento,
         datediff(r.data_primeiro_recebimento, c.data_prevista_chegada) AS dias_atraso_recebimento
  FROM workspace.silver.item_compra c
  LEFT JOIN recebimento r ON c.item_compra_id = r.item_compra_id
),
financeiro AS (
  SELECT fornecedor_id,
         SUM(CASE WHEN esta_em_aberto THEN saldo_em_aberto ELSE 0 END) AS valor_a_pagar_em_aberto,
         SUM(CASE WHEN esta_vencida   THEN saldo_em_aberto ELSE 0 END) AS valor_a_pagar_vencido
  FROM workspace.silver.parcela_pagar
  GROUP BY fornecedor_id
)
SELECT
  i.fornecedor_id,
  f.parceiro_nome                                                     AS fornecedor_nome,
  f.cidade, f.uf,
  COUNT(DISTINCT i.pedido_compra_id)                                  AS qtd_pedidos_compra,
  COUNT(*)                                                            AS qtd_itens_compra,
  ROUND(SUM(i.valor_total), 2)                                        AS valor_total_comprado,
  COUNT(DISTINCT CASE WHEN i.esta_atrasado THEN i.pedido_compra_id END) AS qtd_pedidos_em_atraso,
  ROUND(SUM(CASE WHEN i.esta_atrasado THEN i.qtd_em_aberto ELSE 0 END), 2) AS qtd_unidades_atrasadas,
  ROUND(AVG(CASE WHEN i.data_primeiro_recebimento IS NOT NULL
                 THEN GREATEST(i.dias_atraso_recebimento, 0) END), 1) AS atraso_medio_dias,
  ROUND(100 * AVG(CASE WHEN i.data_primeiro_recebimento IS NOT NULL
                       THEN CASE WHEN i.dias_atraso_recebimento > 0 THEN 1 ELSE 0 END END), 1) AS pct_itens_entregues_com_atraso,
  ROUND(100 * AVG(CASE WHEN i.qtd_recebida > 0
                       THEN CASE WHEN i.qtd_recebida < i.qtd_pedida THEN 1 ELSE 0 END END), 1) AS pct_itens_entregues_parcialmente,
  ROUND(COALESCE(MAX(fin.valor_a_pagar_em_aberto), 0), 2)             AS valor_a_pagar_em_aberto,
  ROUND(COALESCE(MAX(fin.valor_a_pagar_vencido), 0), 2)               AS valor_a_pagar_vencido
FROM itens i
LEFT JOIN workspace.silver.parceiro f ON i.fornecedor_id = f.parceiro_id
LEFT JOIN financeiro fin               ON i.fornecedor_id = fin.fornecedor_id
GROUP BY i.fornecedor_id, f.parceiro_nome, f.cidade, f.uf;

-- COMMAND ----------

-- Venda semanal por produto × CD
CREATE OR REPLACE TABLE workspace.gold.venda_semanal
COMMENT 'Quantidade vendida (pedida), entregue e não entregue por semana, produto e CD, somente pedidos confirmados. Semana começa na segunda-feira. qtd_nao_entregue > 0 indica ruptura observada.'
AS
SELECT
  CAST(date_trunc('WEEK', v.data_pedido) AS DATE) AS semana_inicio,
  v.produto_id, pr.produto_codigo, pr.produto_nome, pr.categoria_nome,
  v.cd_id, cd.cd_codigo,
  ROUND(SUM(v.qtd_pedida), 2)        AS qtd_pedida,
  ROUND(SUM(v.qtd_entregue), 2)      AS qtd_entregue,
  ROUND(SUM(v.qtd_nao_entregue), 2)  AS qtd_nao_entregue,
  COUNT(DISTINCT v.pedido_venda_id)  AS qtd_pedidos,
  ROUND(SUM(v.valor_total), 2)       AS valor_vendido
FROM workspace.silver.item_venda v
JOIN workspace.silver.produto pr                  ON v.produto_id = pr.produto_id
LEFT JOIN workspace.silver.centro_distribuicao cd ON v.cd_id = cd.cd_id
GROUP BY ALL;

-- COMMAND ----------

-- Descrição das colunas
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN nivel_risco COMMENT 'Classificação do produto no CD: ALTO, MÉDIO ou BAIXO (risco de faltar nos próximos horizonte_dias), ESTOQUE PARADO (sem vendas em 90 dias, com estoque) ou FORA DO MIX (sem vendas e sem estoque: o produto não é trabalhado no CD).';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN ordem_risco COMMENT 'Ordem para classificar: 1 = ALTO, 2 = MÉDIO, 3 = BAIXO, 4 = ESTOQUE PARADO, 5 = FORA DO MIX.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN motivo_risco COMMENT 'Explicação em português de por que o produto recebeu essa classificação, com os números usados.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN em_ruptura_agora COMMENT 'true quando o produto já está sem estoque disponível no CD e tem demanda.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_fisico COMMENT 'Quantidade física em estoque no CD na data de corte (stock_quant). É o saldo oficial.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_reservado COMMENT 'Parte do estoque físico já reservada para pedidos de venda ainda não entregues.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_disponivel COMMENT 'Estoque físico menos o reservado: o que ainda pode ser vendido.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN demanda_diaria COMMENT 'Demanda por dia usada no cálculo: a previsão do modelo quando existe (fonte_demanda = PREVISÃO DO MODELO); senão, o maior ritmo entre os últimos 30 e 90 dias.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN fonte_demanda COMMENT 'Origem da demanda_diaria: PREVISÃO DO MODELO (100 pares produto × CD de maior volume) ou MÉDIA HISTÓRICA.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN demanda_historica_diaria COMMENT 'Maior ritmo diário entre os últimos 30 e 90 dias de vendas confirmadas.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN demanda_prevista_diaria COMMENT 'Demanda diária prevista pelo modelo (Prophet) para as 2 primeiras semanas após o corte; vazia fora das 100 séries previstas.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN dias_de_cobertura COMMENT 'Quantos dias o estoque disponível dura no ritmo de demanda_diaria, sem contar compras a chegar.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN data_estimada_ruptura COMMENT 'Data estimada em que o estoque disponível acaba se nenhuma compra chegar (data_corte + dias_de_cobertura).';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN giro_anual_aprox COMMENT 'Giro aproximado: saídas líquidas para clientes nos últimos 365 dias dividido pelo estoque físico atual.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN qtd_compra_em_aberto COMMENT 'Quantidade pedida a fornecedores e ainda não recebida.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN qtd_chegando_no_horizonte COMMENT 'Parte da compra em aberto com chegada prevista até data_corte + horizonte_dias (inclui compras atrasadas).';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN qtd_compra_atrasada COMMENT 'Parte da compra em aberto cuja data prevista de chegada já passou.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_projetado_fim_horizonte COMMENT 'Estoque disponível + compras chegando no horizonte − demanda prevista no horizonte. Negativo indica falta.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_necessario_no_prazo COMMENT 'Demanda durante o prazo de entrega do fornecedor: o estoque que precisa sobrar para aguentar até uma nova compra chegar.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_minimo COMMENT 'Estoque mínimo da regra de reposição do ERP (gatilho de compra). Informativo: não entra na classificação.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN prazo_entrega_dias COMMENT 'Prazo de entrega prometido pelo fornecedor principal, em dias (7 quando não cadastrado).';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN qtd_nao_entregue_90d COMMENT 'Quantidade pedida por clientes e não entregue nos últimos 90 dias: ruptura já observada.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN valor_estoque_disponivel COMMENT 'Estoque disponível × custo atual do produto, em reais.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN cd_codigo COMMENT 'Código do centro de distribuição: BEL (Belém), CAS (Castanhal), MAB (Marabá), STM (Santarém).';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN estoque_pelos_movimentos COMMENT 'Saldo reconstruído pela soma das movimentações concluídas desde o saldo inicial de 2022. Serve só para conferência: o saldo oficial é estoque_fisico (stock_quant).';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN diferenca_saldo_movimentos COMMENT 'estoque_pelos_movimentos − estoque_fisico. Diferente de zero indica que o histórico de movimentações não explica o saldo do ERP.';
ALTER TABLE workspace.gold.risco_ruptura ALTER COLUMN saldo_diverge_dos_movimentos COMMENT 'true quando o saldo do ERP (stock_quant) não bate com a soma das movimentações; a classificação de risco desse produto deve ser lida com cautela.';
ALTER TABLE workspace.gold.desempenho_fornecedor ALTER COLUMN atraso_medio_dias COMMENT 'Média de dias entre a chegada prevista e o primeiro recebimento, considerando só itens recebidos (adiantamentos contam como 0).';
ALTER TABLE workspace.gold.desempenho_fornecedor ALTER COLUMN qtd_pedidos_em_atraso COMMENT 'Pedidos de compra com itens ainda não recebidos e data prevista de chegada já vencida.';
ALTER TABLE workspace.gold.desempenho_fornecedor ALTER COLUMN qtd_unidades_atrasadas COMMENT 'Quantidade de unidades de produto ainda não entregues em pedidos atrasados (não é contagem de itens nem de pedidos).';
ALTER TABLE workspace.gold.compra_em_aberto ALTER COLUMN dias_em_atraso COMMENT 'Dias entre a chegada prevista e a data de corte, para itens atrasados.';

-- COMMAND ----------

-- Tags de domínio
ALTER TABLE workspace.gold.risco_ruptura         SET TAGS ('dominio' = 'estoque',  'camada' = 'gold');
ALTER TABLE workspace.gold.compra_em_aberto      SET TAGS ('dominio' = 'compras',  'camada' = 'gold');
ALTER TABLE workspace.gold.desempenho_fornecedor SET TAGS ('dominio' = 'compras',  'camada' = 'gold');
ALTER TABLE workspace.gold.venda_semanal         SET TAGS ('dominio' = 'vendas',   'camada' = 'gold');

-- COMMAND ----------

-- Conferência: produto × CD por nível de risco
SELECT nivel_risco, cd_codigo, COUNT(*) AS produtos
FROM workspace.gold.risco_ruptura
GROUP BY ALL
ORDER BY MIN(ordem_risco), cd_codigo;