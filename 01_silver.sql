-- Databricks notebook source
-- =====================================================================
-- 01_silver.sql  —  Camada intermediária (silver)
-- Projeto: Giro de Estoque e Ruptura (Desafio dti × Databricks, CESUPA 2026.2)
--
-- Como rodar: notebook no Databricks (compute Serverless) → "Run all".
-- Origem: workspace.bronze.*  (carregada pelo notebook Python)
-- Destino: workspace.silver.*
--
-- O que esta camada resolve (armadilhas do DICIONARIO_DE_DADOS.md):
--   * datas em UTC            → convertidas para America/Belem
--   * textos em JSON          → chave pt_BR extraída
--   * product × template      → join correto por product_tmpl_id
--   * movimentos sem sinal    → sinal e tipo definidos pela "usage" dos locais
--   * cotações                → excluídas de vendas e compras
--   * unidades diferentes     → quantidades convertidas para a UoM do produto
--   * dados pessoais (LGPD)   → mascarados / pseudonimizados
-- =====================================================================

SET TIME ZONE 'UTC';   -- garante que DATE() de um horário já convertido não seja deslocado de novo

CREATE SCHEMA IF NOT EXISTS workspace.silver
COMMENT 'Camada intermediária: dados limpos, tipados, em horário de Belém e com dados pessoais mascarados.';

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 1) Unidades de medida
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.unidade_medida
COMMENT 'Unidades de medida do ERP, com nome em português e fator relativo à unidade de referência.'
AS
SELECT
  id                                     AS unidade_id,
  get_json_object(name, '$.pt_BR')       AS unidade_nome,
  CAST(relative_factor AS DOUBLE)        AS fator_relativo,
  active                                 AS ativo
FROM workspace.bronze.uom_uom;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 2) Produtos (variante + modelo + categoria + fornecedor principal)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.produto
COMMENT 'Um registro por variante de produto (product_product.id, a chave usada em vendas, compras e estoque), já unida ao modelo, à categoria e ao fornecedor principal.'
AS
WITH fornecedor_principal AS (
  SELECT *
  FROM (
    SELECT s.*,
           ROW_NUMBER() OVER (PARTITION BY s.product_tmpl_id ORDER BY s.sequence, s.id) AS rn
    FROM workspace.bronze.product_supplierinfo s
  )
  WHERE rn = 1
)
SELECT
  p.id                                                   AS produto_id,
  p.default_code                                         AS produto_codigo,
  get_json_object(t.name, '$.pt_BR')                     AS produto_nome,
  p.barcode                                              AS codigo_barras,
  t.id                                                   AS modelo_id,
  c.id                                                   AS categoria_id,
  c.complete_name                                        AS categoria_caminho,
  element_at(split(c.complete_name, ' / '), -1)          AS categoria_nome,
  t.type                                                 AS tipo_produto,          -- consu = mercadoria | service = serviço
  COALESCE(t.is_storable, false)                         AS controla_estoque,
  t.x_studio_marca                                       AS marca,
  t.x_studio_validade_dias                               AS validade_dias,
  t.uom_id                                               AS unidade_id,
  u.unidade_nome,
  CAST(t.list_price AS DOUBLE)                           AS preco_venda_atual,
  from_json(p.standard_price, 'map<string,double>')['1'] AS custo_atual,
  fp.partner_id                                          AS fornecedor_principal_id,
  CAST(fp.price AS DOUBLE)                               AS preco_compra_acordado,
  CAST(fp.min_qty AS DOUBLE)                             AS lote_minimo_compra,
  CAST(fp.delay AS INT)                                  AS prazo_entrega_prometido_dias,
  (p.active AND t.active)                                AS ativo
FROM workspace.bronze.product_product p
JOIN workspace.bronze.product_template t  ON p.product_tmpl_id = t.id     -- NUNCA p.id = t.id
LEFT JOIN workspace.bronze.product_category c ON t.categ_id = c.id
LEFT JOIN workspace.silver.unidade_medida u   ON t.uom_id  = u.unidade_id
LEFT JOIN fornecedor_principal fp             ON fp.product_tmpl_id = t.id;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 3) Centros de distribuição e locais
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.centro_distribuicao
COMMENT 'Os 4 CDs da Distribuidora Igarapé: Belém (BEL), Castanhal (CAS), Marabá (MAB) e Santarém (STM).'
AS
SELECT id AS cd_id, code AS cd_codigo, name AS cd_nome, lot_stock_id AS local_estoque_id, active AS ativo
FROM workspace.bronze.stock_warehouse;

CREATE OR REPLACE TABLE workspace.silver.local_estoque
COMMENT 'Locais de estoque. A coluna tipo_local (usage no Odoo) define se é estoque físico (internal), fornecedor, cliente, ajuste/perda (inventory) ou agrupador (view).'
AS
SELECT
  l.id              AS local_id,
  l.complete_name   AS local_nome,
  l.usage           AS tipo_local,
  l.warehouse_id    AS cd_id,
  w.code            AS cd_codigo,
  l.active          AS ativo
FROM workspace.bronze.stock_location l
LEFT JOIN workspace.bronze.stock_warehouse w ON l.warehouse_id = w.id;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 4) Parceiros com LGPD aplicada
--    - documento vira hash (permite deduplicar sem expor o CPF/CNPJ)
--    - nome de pessoa física / contato é substituído por um rótulo
--    - email, telefone, endereço, CEP e cargo não passam para a silver
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.parceiro
COMMENT 'Clientes, fornecedores e contatos. Dados pessoais mascarados (LGPD): documento em hash SHA-256, nomes de pessoas físicas pseudonimizados, contato e endereço removidos.'
AS
WITH base AS (
  SELECT
    p.*,
    NULLIF(regexp_replace(p.vat, '[^0-9]', ''), '') AS doc_limpo
  FROM workspace.bronze.res_partner p
)
SELECT
  b.id                                                   AS parceiro_id,
  CASE
    WHEN b.is_company THEN b.name                        -- razão social de empresa não é dado pessoal
    ELSE concat('Pessoa #', b.id)                        -- pessoa física / contato: pseudônimo
  END                                                    AS parceiro_nome,
  b.is_company                                           AS eh_empresa,
  CASE WHEN length(b.doc_limpo) = 14 THEN 'CNPJ'
       WHEN length(b.doc_limpo) = 11 THEN 'CPF'
       WHEN b.doc_limpo IS NULL      THEN 'SEM DOCUMENTO'
       ELSE 'INVÁLIDO' END                               AS tipo_documento,
  sha2(b.doc_limpo, 256)                                 AS documento_hash,
  initcap(trim(b.city))                                  AS cidade,
  s.code                                                 AS uf,
  b.customer_rank > 0                                    AS eh_cliente,
  b.supplier_rank > 0                                    AS eh_fornecedor,
  b.x_studio_segmento                                    AS segmento_cliente,
  b.parent_id                                            AS empresa_mae_id,
  b.user_id                                              AS vendedor_id,
  b.active                                               AS ativo,
  -- cliente "oficial" quando o mesmo documento foi cadastrado mais de uma vez
  CASE WHEN b.doc_limpo IS NOT NULL AND b.customer_rank > 0
       THEN MIN(b.id) OVER (PARTITION BY b.doc_limpo, b.customer_rank > 0)
       ELSE b.id END                                     AS parceiro_unificado_id
FROM base b
LEFT JOIN workspace.bronze.res_country_state s ON b.state_id = s.id;

CREATE OR REPLACE TABLE workspace.silver.usuario
COMMENT 'Usuários do ERP (vendedores e compradores). Login (e-mail) removido por LGPD.'
AS
SELECT id AS usuario_id, partner_id AS parceiro_id, concat('Usuário #', id) AS usuario_nome, active AS ativo
FROM workspace.bronze.res_users;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 5) Movimentações de estoque (somente concluídas)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.movimento_estoque
COMMENT 'Movimentações de estoque concluídas (state = done), em horário de Belém, com tipo de movimento definido pela natureza dos locais de origem e destino e quantidade na unidade do produto.'
AS
SELECT
  m.id                                                       AS movimento_id,
  m.product_id                                               AS produto_id,
  from_utc_timestamp(m.date, 'America/Belem')                AS data_hora_movimento,
  DATE(from_utc_timestamp(m.date, 'America/Belem'))          AS data_movimento,
  m.location_id                                              AS local_origem_id,
  m.location_dest_id                                         AS local_destino_id,
  lo.usage                                                   AS tipo_local_origem,
  ld.usage                                                   AS tipo_local_destino,
  lo.warehouse_id                                            AS cd_origem_id,
  ld.warehouse_id                                            AS cd_destino_id,
  CASE
    WHEN lo.usage = 'supplier'  AND ld.usage = 'internal' THEN 'COMPRA_RECEBIDA'
    WHEN lo.usage = 'internal'  AND ld.usage = 'customer' THEN 'VENDA_ENTREGUE'
    WHEN lo.usage = 'customer'  AND ld.usage = 'internal' THEN 'DEVOLUCAO_CLIENTE'
    WHEN lo.usage = 'internal'  AND ld.usage = 'supplier' THEN 'DEVOLUCAO_FORNECEDOR'
    WHEN lo.usage = 'inventory' AND ld.usage = 'internal' THEN 'AJUSTE_ENTRADA'
    WHEN lo.usage = 'internal'  AND ld.usage = 'inventory' THEN 'AJUSTE_SAIDA_PERDA'
    WHEN lo.usage = 'internal'  AND ld.usage = 'internal' THEN 'TRANSFERENCIA_INTERNA'
    ELSE 'OUTRO'
  END                                                        AS tipo_movimento,
  -- quantidade convertida para a unidade de medida do produto
  CAST(m.quantity AS DOUBLE)
    * COALESCE(um_mov.fator_relativo, 1) / COALESCE(um_prod.fator_relativo, 1) AS quantidade,
  m.is_inventory                                             AS eh_ajuste_inventario,
  m.reference                                                AS documento_estoque,
  m.origin                                                   AS documento_origem,
  m.sale_line_id                                             AS item_venda_id,
  m.purchase_line_id                                         AS item_compra_id
FROM workspace.bronze.stock_move m
JOIN workspace.bronze.stock_location lo ON m.location_id      = lo.id
JOIN workspace.bronze.stock_location ld ON m.location_dest_id = ld.id
LEFT JOIN workspace.silver.produto p          ON m.product_id  = p.produto_id
LEFT JOIN workspace.silver.unidade_medida um_mov  ON m.product_uom = um_mov.unidade_id
LEFT JOIN workspace.silver.unidade_medida um_prod ON p.unidade_id  = um_prod.unidade_id
WHERE m.state = 'done'
  AND m.product_id IS NOT NULL
  AND m.quantity > 0             -- quantidade nula/zero/negativa fica de fora (contada no 02_qualidade.sql)
  -- datas fora do período da extração ficam de fora (contadas no 02_qualidade.sql).
  -- O limite inferior é 30/12 porque o saldo inicial de 31/12/2022 pode cair em 30/12 após a conversão de fuso.
  AND DATE(from_utc_timestamp(m.date, 'America/Belem')) BETWEEN DATE'2022-12-30' AND DATE'2026-09-30';

-- Visão "por CD": cada movimento vira entrada (+) no CD de destino e/ou saída (−) no CD de origem.
-- É a base para saldo, giro e conciliação com stock_quant.
CREATE OR REPLACE TABLE workspace.silver.movimento_estoque_cd
COMMENT 'Movimentos concluídos explodidos por CD: quantidade_sinal positiva = entrada no CD, negativa = saída do CD. Transferências entre CDs geram uma saída e uma entrada.'
AS
SELECT movimento_id, produto_id, data_movimento, tipo_movimento,
       cd_destino_id AS cd_id, local_destino_id AS local_id, quantidade AS quantidade_sinal
FROM workspace.silver.movimento_estoque
WHERE tipo_local_destino = 'internal'
UNION ALL
SELECT movimento_id, produto_id, data_movimento, tipo_movimento,
       cd_origem_id AS cd_id, local_origem_id AS local_id, -quantidade AS quantidade_sinal
FROM workspace.silver.movimento_estoque
WHERE tipo_local_origem = 'internal';

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 6) Saldo atual (foto do ERP em 30/09/2026)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.saldo_estoque
COMMENT 'Saldo físico e reservado por produto e local interno, conforme stock_quant na data de corte. Produto sem linha aqui tem estoque zero.'
AS
SELECT
  q.product_id                       AS produto_id,
  q.location_id                      AS local_id,
  l.warehouse_id                     AS cd_id,
  CAST(q.quantity AS DOUBLE)          AS quantidade_fisica,
  CAST(q.reserved_quantity AS DOUBLE) AS quantidade_reservada,
  CAST(q.quantity AS DOUBLE) - CAST(q.reserved_quantity AS DOUBLE) AS quantidade_disponivel
FROM workspace.bronze.stock_quant q
JOIN workspace.bronze.stock_location l ON q.location_id = l.id
WHERE l.usage = 'internal';

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 7) Itens de venda (somente pedidos confirmados e mercadorias)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.item_venda
COMMENT 'Itens de pedidos de venda confirmados (state = sale), apenas mercadorias que controlam estoque, sem linhas de observação. Quantidades na unidade do produto. qtd_nao_entregue > 0 indica possível ruptura.'
AS
SELECT
  l.id                                                     AS item_venda_id,
  o.id                                                     AS pedido_venda_id,
  o.name                                                   AS pedido_venda_numero,
  from_utc_timestamp(o.date_order, 'America/Belem')        AS data_hora_pedido,
  DATE(from_utc_timestamp(o.date_order, 'America/Belem'))  AS data_pedido,
  o.warehouse_id                                           AS cd_id,
  o.partner_id                                             AS cliente_id,
  o.user_id                                                AS vendedor_id,
  o.x_studio_canal_venda                                   AS canal_venda,
  l.product_id                                             AS produto_id,
  CAST(l.product_uom_qty AS DOUBLE) * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1) AS qtd_pedida,
  CAST(l.qty_delivered   AS DOUBLE) * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1) AS qtd_entregue,
  GREATEST(CAST(l.product_uom_qty AS DOUBLE) - CAST(l.qty_delivered AS DOUBLE), 0)
    * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1)                                 AS qtd_nao_entregue,
  CAST(l.price_unit AS DOUBLE)                             AS preco_unitario,
  CAST(l.discount AS DOUBLE)                               AS desconto_pct,
  CAST(l.price_subtotal AS DOUBLE)                         AS valor_subtotal,
  CAST(l.price_total AS DOUBLE)                            AS valor_total,
  (l.price_unit = 0)                                       AS eh_bonificacao,
  o.delivery_status                                        AS status_entrega_pedido
FROM workspace.bronze.sale_order_line l
JOIN workspace.bronze.sale_order o     ON l.order_id = o.id
JOIN workspace.silver.produto p        ON l.product_id = p.produto_id
LEFT JOIN workspace.silver.unidade_medida um_l ON l.product_uom = um_l.unidade_id
LEFT JOIN workspace.silver.unidade_medida um_p ON p.unidade_id  = um_p.unidade_id
WHERE o.state = 'sale'                                   -- draft/sent = cotação; cancel = cancelado
  AND (l.display_type IS NULL OR l.display_type = '')    -- remove linhas de observação (line_note)
  AND p.controla_estoque                                 -- remove serviços como frete
  AND l.product_id IS NOT NULL;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 8) Itens de compra (somente pedidos confirmados)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.item_compra
COMMENT 'Itens de pedidos de compra confirmados (state purchase ou done). qtd_em_aberto = pedida − recebida, zerada quando o ERP considera o recebimento encerrado (receipt_status = full). CD obtido pelo tipo de operação (picking_type). Atraso calculado na data de corte 30/09/2026.'
AS
WITH base AS (
  SELECT
    l.*, o.receipt_status, o.origin, o.partner_id, o.user_id, o.name AS pedido_nome,
    o.date_order, o.date_approve, o.picking_type_id,
    COALESCE(l.date_planned, o.date_planned) AS data_planejada,
    (o.receipt_status = 'full') AS recebimento_encerrado
  FROM workspace.bronze.purchase_order_line l
  JOIN workspace.bronze.purchase_order o ON l.order_id = o.id
  WHERE o.state IN ('purchase', 'done')
    AND (l.display_type IS NULL OR l.display_type = '')
    AND l.product_id IS NOT NULL
)
SELECT
  b.id                                                         AS item_compra_id,
  b.order_id                                                   AS pedido_compra_id,
  b.pedido_nome                                                AS pedido_compra_numero,
  b.partner_id                                                 AS fornecedor_id,
  b.user_id                                                    AS comprador_id,
  pt.warehouse_id                                              AS cd_id,
  b.product_id                                                 AS produto_id,
  DATE(from_utc_timestamp(b.date_order,     'America/Belem'))  AS data_pedido,
  DATE(from_utc_timestamp(b.date_approve,   'America/Belem'))  AS data_aprovacao,
  DATE(from_utc_timestamp(b.data_planejada, 'America/Belem'))  AS data_prevista_chegada,
  CAST(b.product_qty  AS DOUBLE) * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1) AS qtd_pedida,
  CAST(b.qty_received AS DOUBLE) * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1) AS qtd_recebida,
  CASE WHEN b.recebimento_encerrado THEN 0
       ELSE GREATEST(CAST(b.product_qty AS DOUBLE) - CAST(b.qty_received AS DOUBLE), 0)
            * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1) END             AS qtd_em_aberto,
  CASE WHEN b.recebimento_encerrado
       THEN GREATEST(CAST(b.product_qty AS DOUBLE) - CAST(b.qty_received AS DOUBLE), 0)
            * COALESCE(um_l.fator_relativo,1) / COALESCE(um_p.fator_relativo,1)
       ELSE 0 END                                                                                AS qtd_nao_entregue_encerrada,
  CAST(b.price_unit AS DOUBLE)                                 AS preco_unitario,
  CAST(b.price_total AS DOUBLE)                                AS valor_total,
  b.receipt_status                                             AS status_recebimento,
  b.origin                                                     AS origem_reposicao,
  (NOT b.recebimento_encerrado
   AND b.product_qty > b.qty_received
   AND DATE(from_utc_timestamp(b.data_planejada, 'America/Belem')) < DATE'2026-09-30') AS esta_atrasado
FROM base b
LEFT JOIN workspace.bronze.stock_picking_type pt ON b.picking_type_id = pt.id
LEFT JOIN workspace.silver.produto p             ON b.product_id = p.produto_id
LEFT JOIN workspace.silver.unidade_medida um_l   ON b.product_uom = um_l.unidade_id
LEFT JOIN workspace.silver.unidade_medida um_p   ON p.unidade_id  = um_p.unidade_id;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 9) Regras de reposição (ponto de pedido)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.regra_reposicao
COMMENT 'Ponto de pedido por produto e CD: estoque mínimo (gatilho de compra), máximo e múltiplo de compra.'
AS
SELECT
  product_id                         AS produto_id,
  warehouse_id                       AS cd_id,
  CAST(product_min_qty AS DOUBLE)    AS estoque_minimo,
  CAST(product_max_qty AS DOUBLE)    AS estoque_maximo,
  CAST(qty_multiple AS DOUBLE)       AS multiplo_compra,
  `trigger`                          AS gatilho,
  DATE(from_utc_timestamp(write_date, 'America/Belem')) AS data_ultima_revisao
FROM workspace.bronze.stock_warehouse_orderpoint
WHERE active;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 10) Contas a pagar (parcelas de faturas de fornecedor)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE workspace.silver.parcela_pagar
COMMENT 'Parcelas de faturas de fornecedor lançadas. saldo_em_aberto já com sinal positivo (o Odoo grava negativo). Vencida = em aberto com vencimento antes de 30/09/2026.'
AS
SELECT
  ml.id                                AS parcela_id,
  m.id                                 AS fatura_id,
  m.ref                                AS numero_nfe,
  m.invoice_origin                     AS pedido_compra_numero,
  ml.partner_id                        AS fornecedor_id,
  m.invoice_date                       AS data_fatura,
  ml.date_maturity                     AS data_vencimento,
  CAST(ml.credit AS DOUBLE)            AS valor_parcela,
  -CAST(ml.amount_residual AS DOUBLE)  AS saldo_em_aberto,
  (ml.amount_residual < 0)             AS esta_em_aberto,
  (ml.amount_residual < 0 AND ml.date_maturity < DATE'2026-09-30') AS esta_vencida
FROM workspace.bronze.account_move_line ml
JOIN workspace.bronze.account_move m ON ml.move_id = m.id
WHERE m.move_type = 'in_invoice'
  AND m.state = 'posted'
  AND ml.credit > 0;

-- COMMAND ----------

-- ---------------------------------------------------------------------
-- 11) Regras de qualidade garantidas na silver (item 8.3)
--     Os registros que violariam estas regras já foram filtrados acima;
--     a partir daqui, qualquer recarga que traga um valor inválido falha.
-- ---------------------------------------------------------------------
ALTER TABLE workspace.silver.movimento_estoque ALTER COLUMN produto_id SET NOT NULL;
ALTER TABLE workspace.silver.movimento_estoque ADD CONSTRAINT quantidade_positiva CHECK (quantidade > 0);
ALTER TABLE workspace.silver.movimento_estoque ADD CONSTRAINT data_no_periodo
  CHECK (data_movimento BETWEEN DATE'2022-12-30' AND DATE'2026-09-30');
ALTER TABLE workspace.silver.item_venda  ALTER COLUMN produto_id SET NOT NULL;
ALTER TABLE workspace.silver.item_compra ALTER COLUMN produto_id SET NOT NULL;

-- COMMAND ----------

-- Conferência rápida
SELECT 'produto' AS tabela, COUNT(*) AS linhas FROM workspace.silver.produto
UNION ALL SELECT 'parceiro',          COUNT(*) FROM workspace.silver.parceiro
UNION ALL SELECT 'movimento_estoque', COUNT(*) FROM workspace.silver.movimento_estoque
UNION ALL SELECT 'saldo_estoque',     COUNT(*) FROM workspace.silver.saldo_estoque
UNION ALL SELECT 'item_venda',        COUNT(*) FROM workspace.silver.item_venda
UNION ALL SELECT 'item_compra',       COUNT(*) FROM workspace.silver.item_compra
UNION ALL SELECT 'regra_reposicao',   COUNT(*) FROM workspace.silver.regra_reposicao
UNION ALL SELECT 'parcela_pagar',     COUNT(*) FROM workspace.silver.parcela_pagar;