-- Databricks notebook source
-- =====================================================================
-- 02c_diagnostico_conciliacao_causa.sql
-- Continuação do 02b. A diferença entre movimentos e stock_quant quase zera
-- no total (−213 unidades), mas não por CD. Estas consultas testam três causas:
--   1) o estoque está no produto certo, mas no local/CD errado?
--   2) algum tipo de movimento (ex.: transferência entre CDs, trânsito) está sendo mal interpretado?
--   3) o saldo bate se usarmos product_uom_qty (demanda) em vez de quantity (realizado)?
-- =====================================================================

-- 1) Somando todos os locais, cada PRODUTO bate com o stock_quant?
--    Se quase todos baterem, o problema é de LOCAL, não de quantidade.
WITH mov AS (
  SELECT produto_id, SUM(quantidade_sinal) AS saldo FROM workspace.silver.movimento_estoque_cd GROUP BY produto_id
),
q AS (
  SELECT produto_id, SUM(quantidade_fisica) AS saldo FROM workspace.silver.saldo_estoque GROUP BY produto_id
)
SELECT
  COUNT(*)                                                                          AS produtos,
  COUNT_IF(ABS(COALESCE(m.saldo, 0) - COALESCE(q.saldo, 0)) > 0.01)                 AS produtos_com_diferenca,
  ROUND(SUM(ABS(COALESCE(m.saldo, 0) - COALESCE(q.saldo, 0))), 2)                   AS dif_absoluta_total
FROM mov m
FULL OUTER JOIN q ON m.produto_id = q.produto_id;

-- COMMAND ----------

-- 2) Que tipos de movimento concluído existem (natureza dos locais de origem e destino)?
--    Procura por locais de trânsito, transferências entre CDs ou quantidades realizadas ≠ demandadas.
SELECT
  lo.usage                                              AS tipo_local_origem,
  ld.usage                                              AS tipo_local_destino,
  (lo.warehouse_id <=> ld.warehouse_id)                 AS mesmo_cd,
  COUNT(*)                                              AS movimentos,
  ROUND(SUM(m.quantity), 0)                             AS soma_quantity,
  ROUND(SUM(m.product_uom_qty), 0)                      AS soma_product_uom_qty,
  COUNT_IF(m.quantity <> m.product_uom_qty)             AS movimentos_com_qtd_diferente
FROM workspace.bronze.stock_move m
JOIN workspace.bronze.stock_location lo ON m.location_id      = lo.id
JOIN workspace.bronze.stock_location ld ON m.location_dest_id = ld.id
WHERE m.state = 'done'
GROUP BY ALL
ORDER BY movimentos DESC;

-- COMMAND ----------

-- 3) A conciliação melhora usando product_uom_qty em vez de quantity?
--    Calculado direto da bronze, sem os filtros da silver, para comparar as duas versões.
WITH mv AS (
  SELECT m.product_id, m.location_id, m.location_dest_id,
         CAST(m.quantity AS DOUBLE)        AS q_realizada,
         CAST(m.product_uom_qty AS DOUBLE) AS q_demanda
  FROM workspace.bronze.stock_move m
  WHERE m.state = 'done' AND m.product_id IS NOT NULL
),
lados AS (
  SELECT mv.product_id, mv.location_dest_id AS local_id, q_realizada AS qr, q_demanda AS qd
  FROM mv JOIN workspace.bronze.stock_location l ON mv.location_dest_id = l.id WHERE l.usage = 'internal'
  UNION ALL
  SELECT mv.product_id, mv.location_id AS local_id, -q_realizada, -q_demanda
  FROM mv JOIN workspace.bronze.stock_location l ON mv.location_id = l.id WHERE l.usage = 'internal'
),
saldo_mov AS (
  SELECT product_id, local_id, SUM(qr) AS saldo_realizado, SUM(qd) AS saldo_demanda FROM lados GROUP BY product_id, local_id
),
saldo_quant AS (
  SELECT product_id, location_id AS local_id, SUM(quantity) AS saldo_quant
  FROM workspace.bronze.stock_quant GROUP BY product_id, location_id
)
SELECT
  COUNT(*)                                                                                   AS combinacoes,
  COUNT_IF(ABS(COALESCE(m.saldo_realizado, 0) - COALESCE(q.saldo_quant, 0)) > 0.01)          AS divergem_usando_quantity,
  COUNT_IF(ABS(COALESCE(m.saldo_demanda, 0)   - COALESCE(q.saldo_quant, 0)) > 0.01)          AS divergem_usando_product_uom_qty
FROM saldo_mov m
FULL OUTER JOIN saldo_quant q ON m.product_id = q.product_id AND m.local_id = q.local_id;