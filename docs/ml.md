# Previsão de demanda (ML)

Modelo que prevê a demanda semanal de cada produto em cada CD. A previsão substitui a média histórica no cálculo do risco de ruptura para os produtos de maior volume.

## Problema

A regra de risco precisa de uma estimativa de demanda para as próximas semanas. A versão inicial usava o maior ritmo de vendas entre os últimos 30 e 90 dias: simples, mas sem tendência nem sazonalidade, e propositalmente alta. O modelo testa se uma previsão de série temporal estima melhor.

## Dados

Tabela `workspace.gold.ml_demanda_semanal` (notebook `04_ml_dataset`):

- 100 séries: os pares produto × CD de maior volume nas últimas 52 semanas.
- 195 semanas completas, de 02/01/2023 a 21/09/2026 (19.500 linhas).
- Alvo: `qtd_pedida`, a quantidade pedida em vendas confirmadas. Semanas sem venda entram como zero (507 semanas, 2,6%).

O recorte em 100 séries mantém o treino dentro do tempo e da cota do Free Edition.

## Treino

AutoML Forecasting (serverless, em preview), experimento `qtd_pedida_ml_demanda_semanal_1796017638797`:

| Parâmetro | Valor |
|---|---|
| Coluna de tempo | `semana_inicio` |
| Frequência | semanal |
| Horizonte | 4 semanas |
| Identificador da série | `serie_id` |
| Métrica principal | SMAPE |
| Feriados | Brasil |
| Algoritmos | ARIMA, Prophet, DeepAR |

Foram testados 29 modelos. O melhor foi um **Prophet**, registrado em `workspace.gold.previsao_demanda` (versão 1).

## Avaliação

Métricas do Prophet no conjunto de teste, comparadas com previsões simples calculadas nas últimas 4 semanas da base (notebook `04b_ml_avaliacao`):

| Método | SMAPE | Erro médio absoluto (unidades/semana) |
|---|---:|---:|
| **Prophet (AutoML)** | **0,241** | **144,3** |
| Média das últimas 13 semanas | 0,281 | 168,6 |
| Maior entre média de 4 e 13 semanas (regra anterior) | 0,285 | 173,6 |
| Última semana | 0,349 | 208,4 |
| Mesma semana do ano anterior | 0,367 | 218,3 |

O modelo erra cerca de **16% menos** que a regra anterior. Outras métricas do Prophet: MAPE 0,359 e cobertura do intervalo de 80% igual a 0,73.

**Ressalvas**
- O AutoML não informa as datas do conjunto de teste; a comparação supõe que são as últimas 4 semanas, padrão para horizonte 4.
- O RMSE registrado pelo AutoML (144,3) é igual ao erro médio absoluto e não bate com a raiz do MSE registrado (cerca de 203); por isso a comparação usa só SMAPE e erro médio absoluto.
- A demanda semanal oscila muito; o Prophet capta bem o nível, mas prevê uma linha quase plana, sem a oscilação de semana a semana.

## Previsão

Notebook `04c_ml_previsao`, gerado pelo AutoML (batch inference) e adaptado para prever as 100 séries e gravar o resultado:

- Tabela `workspace.gold.ml_previsao_demanda`: 400 linhas, semanas de 28/09/2026 a 19/10/2026, previsões negativas truncadas em zero.
- Ambiente: o padrão do serverless (v6, Python 3.12) é incompatível com as dependências do modelo (treinado em Python 3.10). A inferência roda no ambiente **v2 (Python 3.11)** com `cmdstanpy==1.2.4`; sem essa versão, o Prophet não carrega o backend (`'Prophet' object has no attribute 'stan_backend'`).

## Uso no risco de ruptura

Em `gold.risco_ruptura`, para as 100 séries, `demanda_diaria` passa a ser a média das 2 primeiras semanas previstas, dividida por 7 (cobre o horizonte de 14 dias). Nas demais séries, continua a regra anterior. A coluna `fonte_demanda` indica a origem.

Efeito na classificação: ALTO se manteve em 397 produto × CD; MÉDIO passou de 463 para 457 e BAIXO de 1.055 para 1.061. A regra anterior superestimava a demanda dos produtos de maior volume.
