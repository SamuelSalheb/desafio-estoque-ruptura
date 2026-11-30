-- Databricks notebook source
-- Erro (SMAPE) de previsões simples nas últimas 4 semanas da base de treino,
-- para comparar com o modelo do AutoML (Prophet: test_smape = 0,2406; erro médio absoluto = 144,3).
-- SMAPE por ponto = |real − previsto| / ((|real| + |previsto|) / 2); 0 quando ambos são 0.

WITH base AS (
  SELECT serie_id, semana_inicio, qtd_pedida
  FROM workspace.gold.ml_demanda_semanal
),
teste AS (
  SELECT * FROM base WHERE semana_inicio >= DATE'2026-08-31'
),
historico AS (   -- só o que era conhecido antes do período de teste
  SELECT serie_id,
         AVG(CASE WHEN semana_inicio >= DATE'2026-06-01' THEN qtd_pedida END) AS media_13_semanas,
         AVG(CASE WHEN semana_inicio >= DATE'2026-08-03' THEN qtd_pedida END) AS media_4_semanas,
         MAX_BY(qtd_pedida, semana_inicio)                                      AS ultima_semana
  FROM base
  WHERE semana_inicio < DATE'2026-08-31'
  GROUP BY serie_id
),
previsoes AS (
  SELECT t.serie_id, t.qtd_pedida AS real,
         'Média 13 semanas (≈ 90 dias)' AS metodo, h.media_13_semanas AS previsto
  FROM teste t JOIN historico h ON t.serie_id = h.serie_id
  UNION ALL
  SELECT t.serie_id, t.qtd_pedida,
         'Maior entre média 4 e 13 semanas (regra atual)', GREATEST(h.media_4_semanas, h.media_13_semanas)
  FROM teste t JOIN historico h ON t.serie_id = h.serie_id
  UNION ALL
  SELECT t.serie_id, t.qtd_pedida,
         'Última semana', CAST(h.ultima_semana AS DOUBLE)
  FROM teste t JOIN historico h ON t.serie_id = h.serie_id
  UNION ALL
  SELECT t.serie_id, t.qtd_pedida,
         'Mesma semana do ano anterior', CAST(a.qtd_pedida AS DOUBLE)
  FROM teste t JOIN base a ON t.serie_id = a.serie_id AND a.semana_inicio = date_sub(t.semana_inicio, 364)
)
SELECT metodo,
       ROUND(AVG(CASE WHEN real = 0 AND previsto = 0 THEN 0
                      ELSE ABS(real - previsto) / ((ABS(real) + ABS(previsto)) / 2) END), 4) AS smape,
       ROUND(AVG(ABS(real - previsto)), 1) AS erro_medio_absoluto,
       COUNT(*) AS pontos
FROM previsoes
GROUP BY metodo
ORDER BY smape;