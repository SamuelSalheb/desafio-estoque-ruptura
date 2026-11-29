-- Databricks notebook source
-- Calibração do nível MÉDIO (ALTO não muda). Regra escolhida: R3.
--   R0 projetado em 14 dias abaixo do mínimo de reposição (regra original)
--   R1 abaixo do mínimo e sem compra a caminho
--   R2 abaixo da metade do mínimo
--   R3 não cobre o prazo de entrega do fornecedor
-- Em todas, também é MÉDIO quem depende de compra atrasada e cobre menos de 14 dias.

WITH base AS (
  SELECT *,
         COALESCE(estoque_minimo, estoque_necessario_no_prazo)                    AS estoque_minimo_referencia,
         (qtd_compra_atrasada > 0 AND dias_de_cobertura < horizonte_dias)          AS depende_compra_atrasada,
         (qtd_compra_em_aberto - qtd_chegando_no_horizonte) <= 0                   AS sem_compra_apos_horizonte
  FROM workspace.gold.risco_ruptura
  WHERE nivel_risco IN ('ALTO', 'MÉDIO', 'BAIXO')
),
regras AS (
  SELECT 'R0 atual: abaixo do mínimo' AS regra, cd_codigo,
         CASE WHEN nivel_risco = 'ALTO' THEN 'ALTO'
              WHEN estoque_projetado_fim_horizonte < estoque_minimo_referencia OR depende_compra_atrasada THEN 'MÉDIO'
              ELSE 'BAIXO' END AS nivel
  FROM base
  UNION ALL
  SELECT 'R1: abaixo do mínimo e sem compra a caminho', cd_codigo,
         CASE WHEN nivel_risco = 'ALTO' THEN 'ALTO'
              WHEN (estoque_projetado_fim_horizonte < estoque_minimo_referencia AND sem_compra_apos_horizonte)
                   OR depende_compra_atrasada THEN 'MÉDIO'
              ELSE 'BAIXO' END
  FROM base
  UNION ALL
  SELECT 'R2: abaixo da metade do mínimo', cd_codigo,
         CASE WHEN nivel_risco = 'ALTO' THEN 'ALTO'
              WHEN estoque_projetado_fim_horizonte < 0.5 * estoque_minimo_referencia OR depende_compra_atrasada THEN 'MÉDIO'
              ELSE 'BAIXO' END
  FROM base
  UNION ALL
  SELECT 'R3: não cobre o prazo do fornecedor', cd_codigo,
         CASE WHEN nivel_risco = 'ALTO' THEN 'ALTO'
              WHEN estoque_projetado_fim_horizonte < demanda_diaria * prazo_entrega_dias OR depende_compra_atrasada THEN 'MÉDIO'
              ELSE 'BAIXO' END
  FROM base
)
SELECT
  regra,
  COUNT_IF(nivel = 'ALTO')                                  AS alto,
  COUNT_IF(nivel = 'MÉDIO')                                 AS medio,
  COUNT_IF(nivel = 'BAIXO')                                 AS baixo,
  ROUND(100 * COUNT_IF(nivel = 'ALTO')  / COUNT(*), 1)      AS pct_alto,
  ROUND(100 * COUNT_IF(nivel = 'MÉDIO') / COUNT(*), 1)      AS pct_medio,
  ROUND(100 * COUNT_IF(nivel = 'BAIXO') / COUNT(*), 1)      AS pct_baixo
FROM regras
GROUP BY regra
ORDER BY regra;

-- COMMAND ----------

-- Produtos sem demanda: estoque parado × fora do mix
SELECT cd_codigo,
       COUNT(*)                          AS sem_demanda,
       COUNT_IF(estoque_fisico > 0)      AS com_estoque_parado,
       COUNT_IF(estoque_fisico <= 0)     AS fora_do_mix,
       ROUND(SUM(valor_estoque_disponivel), 2) AS valor_estoque_parado
FROM workspace.gold.risco_ruptura
WHERE nivel_risco IN ('ESTOQUE PARADO', 'FORA DO MIX')
GROUP BY cd_codigo
ORDER BY cd_codigo;