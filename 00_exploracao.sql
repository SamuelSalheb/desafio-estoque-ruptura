-- Databricks notebook source
-- MAGIC %md
-- MAGIC # 00 — Preparação do ambiente e exploração inicial
-- MAGIC Criação do schema/volume de dados brutos e primeiras consultas de qualidade sobre a bronze.

-- COMMAND ----------

CREATE SCHEMA IF NOT EXISTS workspace.desafio_estoque;
CREATE VOLUME IF NOT EXISTS workspace.desafio_estoque.bruto;

-- COMMAND ----------

SELECT * FROM read_files('/Volumes/workspace/desafio_estoque/bruto/desafio_estoque/estoque/stock_move/', format => 'parquet') LIMIT 10;

-- COMMAND ----------

SELECT state, COUNT(*) AS qtd FROM workspace.bronze.sale_order GROUP BY state ORDER BY qtd DESC;

-- COMMAND ----------

SELECT state, COUNT(*) AS qtd FROM workspace.bronze.stock_move GROUP BY state ORDER BY qtd DESC;

-- COMMAND ----------

SELECT COUNT(*) AS pedidos_que_mudam_de_dia
FROM workspace.bronze.sale_order
WHERE DATE(date_order) <> DATE(from_utc_timestamp(date_order, 'America/Belem'));

-- COMMAND ----------

SELECT regexp_replace(vat, '[^0-9]', '') AS doc, COUNT(*) AS cadastros
FROM workspace.bronze.res_partner
WHERE customer_rank > 0 AND vat IS NOT NULL
GROUP BY 1 HAVING COUNT(*) > 1
ORDER BY cadastros DESC
LIMIT 20;

-- COMMAND ----------

SELECT phone FROM workspace.bronze.res_partner WHERE phone IS NOT NULL LIMIT 200;
