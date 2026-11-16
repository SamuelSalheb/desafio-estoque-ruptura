-- Databricks notebook source
-- =====================================================================
-- 02d_diagnostico_troca_produto.sql
-- Resultado do 02c: não há transferências nem trânsito, quantity = product_uom_qty,
-- mas 515 de 665 produtos divergem, enquanto o TOTAL geral quase zera.
-- Hipótese: o stock_quant atribui o saldo ao PRODUTO ERRADO (ids trocados ou
-- uso do id do modelo/template no lugar do id da variante).
-- =====================================================================

-- 1) Fatos sobre os ids: variante e modelo têm o mesmo número? Os ids do stock_quant existem como variante ou como modelo?
SELECT
  (SELECT COUNT(*) FROM workspace.bronze.product_product)                                   AS variantes,
  (SELECT COUNT_IF(id <> product_tmpl_id) FROM workspace.bronze.product_product)           AS variantes_com_id_diferente_do_modelo,
  (SELECT COUNT(DISTINCT product_id) FROM workspace.bronze.stock_quant)                    AS produtos_no_stock_quant,
  (SELECT COUNT(DISTINCT q.product_id) FROM workspace.bronze.stock_quant q
     LEFT JOIN workspace.bronze.product_product p ON q.product_id = p.id WHERE p.id IS NULL) AS ids_quant_que_nao_sao_variante,
  (SELECT COUNT(DISTINCT q.product_id) FROM workspace.bronze.stock_quant q
     JOIN workspace.bronze.product_template t ON q.product_id = t.id)                      AS ids_quant_que_existem_como_modelo;

-- COMMAND ----------

-- 2) Testa duas leituras do stock_quant.product_id e conta quantas combinações produto × local passam a bater
WITH mov AS (
  SELECT produto_id, local_id, SUM(quantidade_sinal) AS s
  FROM workspace.silver.movimento_estoque_cd GROUP BY produto_id, local_id
),
q_bruto AS (
  SELECT product_id, location_id AS local_id, SUM(quantity) AS s
  FROM workspace.bronze.stock_quant GROUP BY product_id, location_id
),
q_como_modelo AS (   -- lê o product_id do quant como se fosse o id do MODELO e converte para a variante
  SELECT p.id AS product_id, q.local_id, q.s
  FROM q_bruto q JOIN workspace.bronze.product_product p ON q.product_id = p.product_tmpl_id
),
t AS (
  SELECT 'A: product_id do quant = id da variante (leitura atual)' AS hipotese,
         COUNT(*) AS combinacoes,
         COUNT_IF(ABS(COALESCE(m.s, 0) - COALESCE(q.s, 0)) > 0.01) AS divergem
  FROM mov m FULL OUTER JOIN q_bruto q ON m.produto_id = q.product_id AND m.local_id = q.local_id
  UNION ALL
  SELECT 'B: product_id do quant = id do modelo (template)',
         COUNT(*),
         COUNT_IF(ABS(COALESCE(m.s, 0) - COALESCE(q.s, 0)) > 0.01)
  FROM mov m FULL OUTER JOIN q_como_modelo q ON m.produto_id = q.product_id AND m.local_id = q.local_id
)
SELECT * FROM t;

-- COMMAND ----------

-- 3) Busca genérica: para cada saldo divergente do quant, existe OUTRO produto, no mesmo local,
--    cujo saldo pelos movimentos é exatamente igual? Mostra os pares para enxergar o padrão.
WITH mov AS (
  SELECT produto_id, local_id, SUM(quantidade_sinal) AS s
  FROM workspace.silver.movimento_estoque_cd GROUP BY produto_id, local_id
),
q AS (
  SELECT product_id, location_id AS local_id, SUM(quantity) AS s
  FROM workspace.bronze.stock_quant GROUP BY product_id, location_id
),
diverge AS (
  SELECT q.* FROM q LEFT JOIN mov m ON q.product_id = m.produto_id AND q.local_id = m.local_id
  WHERE ABS(q.s - COALESCE(m.s, 0)) > 0.01 AND q.s <> 0
)
SELECT
  d.local_id,
  d.product_id                    AS id_no_quant,
  pq.default_code                 AS codigo_no_quant,
  pq.product_tmpl_id              AS modelo_do_id_no_quant,
  m.produto_id                    AS id_que_bate_nos_movimentos,
  pm.default_code                 AS codigo_que_bate,
  pm.product_tmpl_id              AS modelo_do_id_que_bate,
  d.s                             AS saldo
FROM diverge d
JOIN mov m ON m.local_id = d.local_id AND ABS(m.s - d.s) <= 0.01 AND m.produto_id <> d.product_id
LEFT JOIN workspace.bronze.product_product pq ON d.product_id = pq.id
LEFT JOIN workspace.bronze.product_product pm ON m.produto_id = pm.id
ORDER BY d.local_id, d.product_id
LIMIT 50;