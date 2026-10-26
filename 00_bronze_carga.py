# Databricks notebook source
# MAGIC %md
# MAGIC # 00 — Carga da camada bronze
# MAGIC Lê cada tabela `.parquet` extraída do ERP (volume `workspace.desafio_estoque.bruto`) e grava como tabela Delta em `workspace.bronze`,
# MAGIC acrescentando duas colunas de rastreio: `_bronze_arquivo` (arquivo de origem) e `_bronze_carga_em` (momento da carga).

# COMMAND ----------

import os
from pyspark.sql import functions as F

base = "/Volumes/workspace/desafio_estoque/bruto/desafio_estoque"
spark.sql("CREATE SCHEMA IF NOT EXISTS workspace.bronze")

resultado = []
for grupo in ["cadastros", "compras", "estoque", "vendas", "financeiro"]:
    for tabela in sorted(os.listdir(f"{base}/{grupo}")):
        caminho = f"{base}/{grupo}/{tabela}/"
        destino = f"workspace.bronze.{tabela}"
        try:
            df = spark.read.parquet(caminho).select(
                "*",
                F.col("_metadata.file_path").alias("_bronze_arquivo"),
                F.current_timestamp().alias("_bronze_carga_em"),
            )
            df.write.mode("overwrite").option("overwriteSchema", "true").saveAsTable(destino)
            n = spark.table(destino).count()
            resultado.append((grupo, tabela, n, "ok"))
            print(f"{destino}: {n:,} linhas")
        except Exception as e:
            resultado.append((grupo, tabela, None, f"ERRO: {str(e)[:120]}"))
            print(f"{destino}: ERRO -> {str(e)[:120]}")

display(spark.createDataFrame(resultado, "grupo string, tabela string, linhas long, status string"))
