# Avaliação offline do otimizador de vídeo

Sessão `1796818633751870_hmbd3t`; entrada: `pose_graph_replay.json` exportado pelo aplicativo. O reprodutor do otimizador atual reproduziu exatamente a correção máxima de 11,129414717° e os residuais 0,630223807° → 0,489183823° (`baselineVerified: true`). Nenhum resultado abaixo representa um panorama validado.

## Dependência da ordem no otimizador atual

| Ordem | Varreduras | Correção máxima | Nós ≥8° | Residual final |
| --- | ---: | ---: | ---: | ---: |
| Original | 28 | 11,129° | 9 | 0,4892° |
| Reversa | 28 | 11,160° | 25 | 0,4925° |
| Original | 112 | 11,129° | 9 | 0,4892° |
| Reversa | 112 | 11,154° | 27 | 0,4925° |

A diferença não desaparece com mais varreduras. A atualização sequencial e a reaplicação do prior após cada aresta produzem soluções sensíveis à ordem. No nó terminal 1370, o peso robusto da aresta 1369→1370 foi 13, 48 e 48 nas três passagens; a correção do nó cresceu de 8,950° a 10,835° e 11,129°. Diminuir experimentalmente o peso dessa única aresta para 6 reduz a correção do nó a 8,26°, mas o trecho 1505–1512 continua acima de 8°.

## Candidato simultâneo: apenas experimento

`tool/evaluate_video_pose_solver.py` calcula propostas com as poses da iteração anterior, soma todas as restrições visuais para cada nó e inclui um único termo sensorial por nó. Mantém o nó âncora e as três passagens de reponderação robusta. Esse candidato tem **outra função objetivo**; o peso explícito do prior ainda não foi calibrado com a incerteza física dos sensores e não pode ser escolhido para simplesmente satisfazer o limite de 8°.

Nove arestas de loop/cross-ring foram reservadas fora do treinamento, conservando a conectividade dos 2268 nós. Os residuais abaixo são médias por aresta em graus. A ordem invertida no candidato muda as poses por menos de 0,000003°.

| Algoritmo e prior | Máxima | Nós ≥8° | Residual das arestas de treino | Residual das nove reservadas |
| --- | ---: | ---: | ---: | ---: |
| Atual, ordem original | 11,152° | 9 | 0,4749° | 4,3883° |
| Atual, ordem reversa | 11,164° | 26 | 0,4740° | 5,2254° |
| Simultâneo, prior 1 | 11,159° | 2 | 0,4149° | 3,6741° |
| Simultâneo, prior 2 | 8,876° | 1 | 0,4467° | 3,8237° |
| Simultâneo, prior 4 | 6,125° | 0 | 0,4823° | 4,0008° |

O prior 4 passa numericamente pelo gate, mas piora o erro reservado frente aos priors 1 e 2. A aresta forte 1677→1922, por exemplo, passa de 2,79° (prior 1) a 4,47° (prior 4). Isso impede concluir que prior 4 é uma correção geométrica. As nove arestas reservadas são uma amostra determinística de uma única sessão; algumas são fracas e esse conjunto não constitui validação independente completa.

## Inspeção pontual do vídeo original

O MP4 da sessão já exportada foi inspecionado nos instantes aproximados de 136,5–137,5 s e 150,4–151,3 s, sem recaptura. Perto do nó 1370, os frames mostram uma superfície próxima, lisa e com detalhes desfocados, atravessada por poucas linhas de alto contraste; a composição e a luminância mudam rapidamente durante a rotação. Perto de 1505–1512 predomina o teto liso com uma junta longitudinal e uma luminária parcialmente saturada. Esses frames tornam plausível uma distribuição geométrica fraca apesar da contagem elevada de inliers. A inspeção visual não determina se os vetores de correspondência ou o sensor estão corretos, nem estima o efeito de rolling shutter.

Os metadados Camera2 registram 20 ms de exposição e 32,225 ms de `rollingShutterSkewNanos` nesses dois trechos. O giroscópio próximo às exposições de 1369–1370 registra magnitudes aproximadas de 106–135°/s; durante 32,225 ms isso corresponderia a um comprimento angular de aproximadamente 3,4–4,3°, sem determinar a direção ou a distorção real de cada linha. No trecho 1505–1512, as magnitudes próximas são da ordem de 16–23°/s, correspondendo a cerca de 0,5–0,7° por leitura completa. Assim, o readout pode ser relevante em 1370, mas esses números isoladamente não explicam as divergências locais de até 2,4° no anel 4. Nenhuma correção de rolling shutter foi aplicada ou validada.

## Decisão

O otimizador atual merece substituição por uma formulação com objetivo explícito e resultado estável sob permutação das arestas, mas o experimento ainda não estabelece um prior sensorial confiável nem valida o alinhamento das imagens. Não alterar o otimizador Android ou o gate de 8° com base somente nesta varredura de parâmetros. Antes de uma nova execução completa no telefone, auditar as correspondências e o tempo do sensor nas arestas 1365–1370; buscar restrições independentes na vizinhança de 1505–1512; e selecionar o prior usando incerteza sensorial e validação visual fora da amostra.
