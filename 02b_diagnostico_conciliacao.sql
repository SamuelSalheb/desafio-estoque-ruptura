-- Databricks notebook source
-- =====================================================================
-- 02b_diagnostico_conciliacao.sql
-- Investiga a verificação "saldo dos movimentos ≠ stock_quant", que deu
-- 1.099 de 2.089 combinações produto × local (52,6%) no 02_qualidade.
-- Objetivo: descobrir se a diferença é pequena e espalhada (ruído),
-- concentrada (erro de cálculo nosso) ou um problema plantado na base.
-- =====================================================================

CREATE OR REPLACE TEMP VIEW conciliacao AS
WITH mov AS (
  SELECT produto_id, local_id,
         SUM(quantidade_sinal) AS saldo_movimentos,
         SUM(CASE WHEN tipo_movimento IN ('AJUSTE_ENTRADA', 'AJUSTE_SAIDA_PERDA') THEN quantidade_sinal ELSE 0 END) AS saldo_ajustes,
         SUM(CASE WHEN data_movimento <= DATE'2022-12-31' THEN quantidade_sinal ELSE 0 END) AS saldo_inicial
  FROM workspace.silver.movimento_estoque_cd
  GROUP BY produto_id, local_id
),
q AS (
  SELECT produto_id, local_id, SUM(quantidade_fisica) AS saldo_quant
  FROM workspace.silver.saldo_estoque
  GROUP BY produto_id, local_id
)
SELECT
  COALESCE(m.produto_id, q.produto_id) AS produto_id,
  COALESCE(m.local_id, q.local_id)     AS local_id,
  COALESCE(m.saldo_movimentos, 0)      AS saldo_movimentos,
  COALESCE(q.saldo_quant, 0)           AS saldo_quant,
  COALESCE(m.saldo_movimentos, 0) - COALESCE(q.saldo_quant, 0) AS diferenca,
  m.saldo_ajustes, m.saldo_inicial,
  CASE WHEN q.produto_id IS NULL THEN 'só nos movimentos'
       WHEN m.produto_id IS NULL THEN 'só no stock_quant'
       ELSE 'nos dois' END             AS presenca
FROM mov m
FULL OUTER JOIN q ON m.produto_id = q.produto_id AND m.local_id = q.local_id;

-- COMMAND ----------

-- 1) Visão geral: as diferenças são grandes ou pequenas? Para mais ou para menos?
SELECT
  presenca,
  CASE WHEN ABS(diferenca) <= 0.01 THEN 'igual'
       WHEN diferenca > 0          THEN 'movimentos MAIOR que stock_quant'
       ELSE                             'movimentos MENOR que stock_quant' END AS sentido,
  COUNT(*)                                                    AS combinacoes,
  ROUND(AVG(ABS(diferenca)), 2)                               AS dif_media_abs,
  ROUND(percentile(ABS(diferenca), 0.5), 2)                   AS dif_mediana_abs,
  ROUND(MAX(ABS(diferenca)), 2)                               AS dif_maxima_abs,
  ROUND(100 * AVG(ABS(diferenca) / NULLIF(ABS(saldo_quant), 0)), 1) AS dif_media_pct_do_quant,
  ROUND(SUM(diferenca), 2)                                    AS dif_total_com_sinal
FROM conciliacao
GROUP BY ALL
ORDER BY presenca, sentido;

-- COMMAND ----------

-- 2) A diferença se concentra em algum CD?
SELECT l.cd_codigo,
       COUNT(*)                                   AS combinacoes,
       COUNT_IF(ABS(c.diferenca) > 0.01)          AS com_diferenca,
       ROUND(SUM(c.diferenca), 2)                 AS dif_total_com_sinal
FROM conciliacao c
LEFT JOIN workspace.silver.local_estoque l ON c.local_id = l.local_id
GROUP BY l.cd_codigo
ORDER BY l.cd_codigo;

-- COMMAND ----------

-- 3) Os 20 maiores casos, para olhar de perto
SELECT p.produto_codigo, p.produto_nome, l.local_nome, c.presenca,
       ROUND(c.saldo_movimentos, 2) AS saldo_movimentos,
       ROUND(c.saldo_quant, 2)      AS saldo_quant,
       ROUND(c.diferenca, 2)        AS diferenca,
       ROUND(c.saldo_inicial, 2)    AS saldo_inicial_2022,
       ROUND(c.saldo_ajustes, 2)    AS saldo_ajustes
FROM conciliacao c
LEFT JOIN workspace.silver.produto p       ON c.produto_id = p.produto_id
LEFT JOIN workspace.silver.local_estoque l ON c.local_id = l.local_id
WHERE ABS(c.diferenca) > 0.01
ORDER BY ABS(c.diferenca) DESC
LIMIT 20;