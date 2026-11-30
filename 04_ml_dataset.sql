-- Databricks notebook source
-- Base de treino do modelo de previsão de demanda semanal.
-- Séries: os 100 pares produto × CD de maior volume nas últimas 52 semanas.
-- Semanas completas de 02/01/2023 a 21/09/2026; semana sem venda = 0.

CREATE OR REPLACE TABLE workspace.gold.ml_demanda_semanal
COMMENT 'Demanda semanal (quantidade pedida em vendas confirmadas) dos 100 pares produto × CD de maior volume, com semanas sem venda preenchidas com zero. Base de treino do modelo de previsão.'
AS
WITH semanas AS (
  SELECT explode(sequence(DATE'2023-01-02', DATE'2026-09-21', INTERVAL 7 DAY)) AS semana_inicio
),
top_series AS (
  SELECT produto_id, cd_id, SUM(qtd_pedida) AS volume
  FROM workspace.gold.venda_semanal
  WHERE semana_inicio BETWEEN DATE'2025-09-22' AND DATE'2026-09-21'
  GROUP BY produto_id, cd_id
  ORDER BY volume DESC
  LIMIT 100
)
SELECT
  s.semana_inicio,
  concat(p.produto_codigo, '_', cd.cd_codigo)  AS serie_id,
  t.produto_id,
  p.produto_nome,
  p.categoria_nome,
  cd.cd_codigo,
  COALESCE(v.qtd_pedida, 0)                    AS qtd_pedida
FROM top_series t
CROSS JOIN semanas s
JOIN workspace.silver.produto p                ON t.produto_id = p.produto_id
JOIN workspace.silver.centro_distribuicao cd   ON t.cd_id = cd.cd_id
LEFT JOIN workspace.gold.venda_semanal v
  ON v.produto_id = t.produto_id AND v.cd_id = t.cd_id AND v.semana_inicio = s.semana_inicio;

-- COMMAND ----------

-- Conferência: 100 séries × 195 semanas
SELECT COUNT(DISTINCT serie_id) AS series,
       COUNT(DISTINCT semana_inicio) AS semanas,
       COUNT(*) AS linhas,
       COUNT_IF(qtd_pedida = 0) AS semanas_sem_venda
FROM workspace.gold.ml_demanda_semanal;