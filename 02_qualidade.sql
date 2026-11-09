-- Databricks notebook source
-- =====================================================================
-- 02_qualidade.sql  —  Verificações de qualidade de dados (item 8.3)
--
-- Rode DEPOIS do 01_silver.sql. Cada execução ACRESCENTA uma rodada de
-- resultados em workspace.silver.qualidade_resultado, criando um histórico
-- que serve de evidência para a banca. O SELECT final mostra a última rodada.
--
-- severidade:  ERRO  = viola uma regra do negócio (o registro foi filtrado na silver)
--              AVISO = não é erro, mas precisa ser tratado nas métricas
--              INFO  = fato da base que vale registrar
-- =====================================================================

-- COMMAND ----------

CREATE TABLE IF NOT EXISTS workspace.silver.qualidade_resultado (
  rodada_em        TIMESTAMP COMMENT 'Momento da execução das verificações',
  verificacao      STRING    COMMENT 'Nome da regra verificada',
  tabela           STRING    COMMENT 'Tabela bronze verificada',
  severidade       STRING    COMMENT 'ERRO, AVISO ou INFO',
  linhas_afetadas  BIGINT    COMMENT 'Quantidade de registros que caem na regra',
  total_linhas     BIGINT    COMMENT 'Total de registros considerados',
  tratamento       STRING    COMMENT 'O que a silver faz com esses registros'
)
COMMENT 'Histórico das verificações de qualidade de dados executadas sobre a camada bronze.';

-- COMMAND ----------

INSERT INTO workspace.silver.qualidade_resultado
WITH
mv AS (SELECT * FROM workspace.bronze.stock_move),
sol AS (SELECT * FROM workspace.bronze.sale_order_line),
pol AS (SELECT * FROM workspace.bronze.purchase_order_line),
pp AS (SELECT id FROM workspace.bronze.product_product),
-- conciliação: saldo calculado pelos movimentos × stock_quant, por produto e local
saldo_mov AS (
  SELECT produto_id, local_id, SUM(quantidade_sinal) AS saldo_calc
  FROM workspace.silver.movimento_estoque_cd GROUP BY 1, 2
),
saldo_quant AS (
  SELECT produto_id, local_id, SUM(quantidade_fisica) AS saldo_quant
  FROM workspace.silver.saldo_estoque GROUP BY 1, 2
),
conc AS (
  SELECT COALESCE(m.produto_id, q.produto_id) AS produto_id,
         ABS(COALESCE(m.saldo_calc, 0) - COALESCE(q.saldo_quant, 0)) AS dif
  FROM saldo_mov m FULL OUTER JOIN saldo_quant q
    ON m.produto_id = q.produto_id AND m.local_id = q.local_id
),
docs AS (
  SELECT regexp_replace(vat, '[^0-9]', '') AS doc, COUNT(*) AS n
  FROM workspace.bronze.res_partner
  WHERE customer_rank > 0 AND vat IS NOT NULL AND regexp_replace(vat, '[^0-9]', '') <> ''
  GROUP BY 1
)
SELECT current_timestamp(), * FROM (
  -- ---------- stock_move ----------
  SELECT 'Movimento sem produto', 'stock_move', 'ERRO',
         COUNT_IF(product_id IS NULL), COUNT(*), 'Excluído da silver' FROM mv
  UNION ALL
  SELECT 'Movimento concluído com quantidade <= 0 ou nula', 'stock_move', 'ERRO',
         COUNT_IF(state = 'done' AND (quantity IS NULL OR quantity <= 0)), COUNT_IF(state = 'done'), 'Excluído da silver' FROM mv
  UNION ALL
  SELECT 'Movimento concluído com data fora de 30/12/2022–30/09/2026', 'stock_move', 'ERRO',
         COUNT_IF(state = 'done' AND (date IS NULL OR DATE(from_utc_timestamp(date, 'America/Belem'))
                  NOT BETWEEN DATE'2022-12-30' AND DATE'2026-09-30')),
         COUNT_IF(state = 'done'), 'Excluído da silver' FROM mv
  UNION ALL
  SELECT 'Movimento com produto inexistente em product_product', 'stock_move', 'ERRO',
         COUNT_IF(mv.product_id IS NOT NULL AND pp.id IS NULL), COUNT(*), 'Fica sem dados de produto'
  FROM mv LEFT JOIN pp ON mv.product_id = pp.id
  UNION ALL
  SELECT 'Movimento sem warehouse_id preenchido', 'stock_move', 'INFO',
         COUNT_IF(warehouse_id IS NULL), COUNT(*), 'CD obtido pelo local interno' FROM mv
  UNION ALL
  SELECT 'Movimento não concluído (não altera estoque)', 'stock_move', 'INFO',
         COUNT_IF(state <> 'done'), COUNT(*), 'Excluído da silver' FROM mv
  UNION ALL
  SELECT 'Movimento em unidade diferente da unidade do produto', 'stock_move', 'AVISO',
         COUNT_IF(mv.product_uom <> t.uom_id), COUNT(*), 'Quantidade convertida pelo fator da UoM'
  FROM mv JOIN workspace.bronze.product_product p ON mv.product_id = p.id
          JOIN workspace.bronze.product_template t ON p.product_tmpl_id = t.id
  UNION ALL
  -- ---------- conciliação ----------
  SELECT 'Produto×local com saldo dos movimentos ≠ stock_quant (dif > 0,01)', 'stock_quant', 'AVISO',
         COUNT_IF(dif > 0.01), COUNT(*), 'Painel usa stock_quant como saldo oficial' FROM conc
  UNION ALL
  -- ---------- vendas ----------
  SELECT 'Item de venda (mercadoria) sem produto', 'sale_order_line', 'ERRO',
         COUNT_IF(product_id IS NULL AND (display_type IS NULL OR display_type = '')), COUNT(*), 'Excluído da silver' FROM sol
  UNION ALL
  SELECT 'Linha de observação (line_note)', 'sale_order_line', 'INFO',
         COUNT_IF(display_type = 'line_note'), COUNT(*), 'Excluída da silver' FROM sol
  UNION ALL
  SELECT 'Item com quantidade entregue menor que a pedida (possível ruptura)', 'sale_order_line', 'AVISO',
         COUNT_IF(qty_delivered < product_uom_qty AND state = 'sale'), COUNT_IF(state = 'sale'), 'Mantido: qtd_nao_entregue' FROM sol
  UNION ALL
  SELECT 'Item de mercadoria com preço zero (bonificação)', 'sale_order_line', 'INFO',
         COUNT_IF(price_unit = 0 AND product_id IS NOT NULL), COUNT(*), 'Mantido: eh_bonificacao = true' FROM sol
  UNION ALL
  SELECT 'Pedido de venda que muda de dia ao converter de UTC para Belém', 'sale_order', 'AVISO',
         COUNT_IF(DATE(date_order) <> DATE(from_utc_timestamp(date_order, 'America/Belem'))), COUNT(*),
         'Datas convertidas para America/Belem' FROM workspace.bronze.sale_order
  UNION ALL
  SELECT 'Pedido de venda que é cotação (draft/sent)', 'sale_order', 'INFO',
         COUNT_IF(state IN ('draft', 'sent')), COUNT(*), 'Excluído da silver' FROM workspace.bronze.sale_order
  UNION ALL
  -- ---------- compras ----------
  SELECT 'Item de compra com recebido maior que o pedido', 'purchase_order_line', 'AVISO',
         COUNT_IF(qty_received > product_qty), COUNT(*), 'qtd_em_aberto limitada a zero' FROM pol
  UNION ALL
  SELECT 'Pedido de compra que é cotação (draft/sent)', 'purchase_order', 'INFO',
         COUNT_IF(state IN ('draft', 'sent')), COUNT(*), 'Excluído da silver' FROM workspace.bronze.purchase_order
  UNION ALL
  -- ---------- cadastros ----------
  SELECT 'Cliente cadastrado mais de uma vez (mesmo CPF/CNPJ)', 'res_partner', 'AVISO',
         COALESCE(SUM(n - 1), 0), (SELECT COUNT_IF(customer_rank > 0) FROM workspace.bronze.res_partner),
         'Unificado em parceiro_unificado_id' FROM docs WHERE n > 1
  UNION ALL
  SELECT 'Documento com tamanho inválido (nem CPF nem CNPJ)', 'res_partner', 'AVISO',
         COUNT_IF(vat IS NOT NULL AND length(regexp_replace(vat, '[^0-9]', '')) NOT IN (11, 14)), COUNT(*),
         'tipo_documento = INVÁLIDO' FROM workspace.bronze.res_partner
  UNION ALL
  SELECT 'Telefone fora do padrão (DDD + 8 ou 9 dígitos)', 'res_partner', 'INFO',
         COUNT_IF(phone IS NOT NULL AND length(regexp_replace(regexp_replace(phone, '[^0-9]', ''), '^55', '')) NOT IN (10, 11)),
         COUNT_IF(phone IS NOT NULL), 'Telefone não vai para a silver (LGPD)' FROM workspace.bronze.res_partner
  UNION ALL
  SELECT 'Produto com nome sem tradução pt_BR', 'product_template', 'AVISO',
         COUNT_IF(get_json_object(name, '$.pt_BR') IS NULL), COUNT(*), 'Revisar manualmente' FROM workspace.bronze.product_template
  UNION ALL
  SELECT 'Produto estocável sem regra de reposição', 'stock_warehouse_orderpoint', 'INFO',
         COUNT_IF(r.product_id IS NULL), COUNT(*), 'Risco calculado só pela cobertura'
  FROM (SELECT p.id FROM workspace.bronze.product_product p
        JOIN workspace.bronze.product_template t ON p.product_tmpl_id = t.id
        WHERE t.is_storable AND p.active) prod
  LEFT JOIN (SELECT DISTINCT product_id FROM workspace.bronze.stock_warehouse_orderpoint WHERE active) r
    ON prod.id = r.product_id
);

-- COMMAND ----------

-- Resultado da última rodada (copie para o documento de qualidade)
SELECT verificacao, tabela, severidade, linhas_afetadas, total_linhas,
       ROUND(100 * linhas_afetadas / NULLIF(total_linhas, 0), 2) AS pct,
       tratamento
FROM workspace.silver.qualidade_resultado
WHERE rodada_em = (SELECT MAX(rodada_em) FROM workspace.silver.qualidade_resultado)
ORDER BY CASE severidade WHEN 'ERRO' THEN 1 WHEN 'AVISO' THEN 2 ELSE 3 END, linhas_afetadas DESC;