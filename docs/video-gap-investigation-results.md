# Rupturas do grafo visual — sessão 1796818633751870_hmbd3t

Repositório `Pedr0Henriq/sphere_360`, branch existente `feature/video-capture`. Os arquivos brutos foram copiados integralmente antes do teste para `tool/output/video-gap-investigation/original-session.tar`. Os artefatos experimentais ficam nessa pasta ignorada pelo Git. Não houve nova captura, alteração do plano de sete anéis, integração livre de trajetória pelo giroscópio ou mudança do limite de 8°.

## Baseline e protocolo

O baseline é o relatório da própria sessão antes desta alteração: 2268 nós, 2261 arestas LK, 17 loops, três cross-ring, componentes [942, 881, 429, 16], correção máxima 9,429982° e sete nós ≥8°. O panorama era `sensor_diagnostic`, 2048×1024, com 32 fontes e descontinuidades visíveis. Foram mantidos o vídeo de 226,701 s em 3264×1836, os intrínsecos, o crop, a associação container/exposição, o SLERP e a seleção por cobertura.

O patch fornecido foi aplicado com `git apply` e estendido para auditar os brackets de interpolação, os passos brutos da orientação e o offset entre PTS. O script não cria arestas. O experimento independente usa OpenCV Python 5.0, NumPy/SVD e seeks aproximados; seus matches e candidatos geométricos não são evidência de aceitação no Android. O experimento geométrico Python usa 240 tentativas RANSAC e RNG NumPy; o teste no dispositivo mantém as 72 tentativas da configuração anterior, usa a dependência fixada OpenCV Android 4.10.0 e os PTS exatos do decoder. Não se comparam essas aceitações como se fossem o mesmo experimento.

## Salto 1011→1012: origem demonstrada

As exposições dos nós estão em 836149232222584 e 836149332193729 ns, intervalo de 99,971145 ms. O quaternion muda 12,274538°, contra aproximadamente 3,017372° pelo produto da velocidade média amostrada do giroscópio e o intervalo. O aplicativo agora também calcula a integral trapezoidal da magnitude da velocidade, recortada aos endpoints das exposições, com verificação dos gaps; ela é uma estimativa de comprimento angular, não uma orientação integrada.

Há uma descontinuidade diretamente nos eventos brutos `TYPE_ROTATION_VECTOR`: entre 836149283906938 e 836149293884751 ns, separados por 9,977813 ms, a orientação muda 9,619435°. A precisão reportada permanece 3. Os brackets usados pelo SLERP têm 9,978594 e 9,977813 ms; a reconstrução independente reproduz os quaternions do baseline com erro de 0° e 0,0000017°. Os offsets entre PTS do encoder e container são 3428 e 3433 µs. Portanto, o salto não foi introduzido pelo SLERP nem por um gap temporal nesses dados. O mecanismo interno da fusão do fabricante não pode ser identificado apenas pelos eventos disponíveis.

Os dados brutos e as poses originais não são substituídos. Uma discrepância local de orientação acima do comprimento angular estimado pelo gyro +5° reduz somente a confiança do prior dos dois endpoints para 0,25. O relatório identifica os nós, a evidência e a política. Os testes impedem que um giro rápido compatível com o gyro ou dados insuficientes sejam classificados automaticamente como essa anomalia. A divergência visual/inercial de 8° continua obrigatória; o tratamento de confiança não autoriza a aresta nem esconde correções globais ≥8°.

## Recuperação temporal e segurança geométrica

As duas tentativas LK anteriores permanecem em 640×360 e 320×180. As contagens de cantos, perdas por status, erro forward-backward e limites da imagem são registradas separadamente. Cada par consecutivo ainda rejeitado entra numa lista de endpoints para um passe adicional do decoder. Somente os endpoints solicitados são amostrados em 1280×720; não se extraem features dos 6801 frames nessa resolução. O passe atual ainda decodifica sequencialmente o vídeo, e seu custo é medido separadamente.

A recuperação tenta ORB e, se necessário, SIFT. A presença de `org/opencv/features2d/SIFT.class` foi verificada no AAR fixado em 4.10.0 e a chamada foi compilada nessa dependência. SIFT é usado apenas nessas poucas rupturas. No máximo um frame anterior de luma 1280×720 é retido entre chamadas, mais descritores limitados. Os descritores SIFT de cada par são liberados após o matching. O perfil registra frames amostrados, CPU do processo, tempo, heap nativo amostrado e bytes de descritores.

Todos os métodos exigem pelo menos 16 matches únicos, RANSAC calibrado com 72 tentativas e limiar de 2°, pelo menos 12 inliers e razão de inliers ≥45%, divergência visual/inercial ≤8° e, para a recuperação por descritores, ocupação de pelo menos quatro células espaciais em ambas as imagens. Matches preliminares ou movimento medido apenas pelo gyro nunca declaram conectividade visual.

O ajuste de rotação exclusivo do vídeo usa uma diagonalização simétrica de Davenport por Jacobi. O refinador compartilhado com fotografia permanece intacto. Isso evita depender de 24 iterações fixas de potência em conjuntos estreitos de raios. O consenso é recalculado após os reajustes: um índice que passou no RANSAC preliminar não continua automaticamente inlier se a rotação final não o explica. Os testes cobrem clusters estreitos, rotação de eixo geral de 145°, outliers e o residual de todos os inliers finais. Pares selecionados pelo relatório anterior recebem uma auditoria adicional do estimador legado, sem adicionar restrições a partir desse diagnóstico.

## Arestas entre anéis e pré-alinhamento

Além do matching anterior, os candidatos cross-ring rejeitados são testados com busca restrita à sobreposição retangular projetada nos dois sentidos, teste de razão recíproco e gate angular de busca. A projeção usa os intrínsecos e a rotação do sensor; é apenas um filtro de busca e nunca constitui uma aresta. Os candidatos são distribuídos entre os anéis de origem antes do limite de dez tentativas, preservando diversidade entre anéis adjacentes. A aceitação continua exigindo toda a validação geométrica.

O experimento offline avaliou os três cross-ring aceitos do baseline e 24 candidatos de anéis adjacentes em componentes distintos. Comparou matching completo, máscaras de sobreposição e warp pré-alinhado por homografia de rotação. Na amostra, as máscaras aumentaram suporte em alguns pares, como 132→521 (34→42 inliers experimentais); o warp chegou a 61 nesse par, mas não aumentou de forma consistente a quantidade de candidatos que passavam todos os gates. O warp não foi incorporado à retenção de landmarks do aplicativo: armazenar suas imagens aumentaria custo sem ganho de aceitação demonstrado. Os números e as rejeições estão em `offline-cross-ring.json`.

No teste offline temporal, ORB teve 71 matches únicos coerentes em 417→418, mas distribuição insuficiente nas células; SIFT forneceu 35 inliers em cinco células de cada imagem. Isso ilustra por que não se aceitou a contagem preliminar de 77 matches como uma aresta. Em 1370→1371, o sensor muda 14,746995° e o gyro é compatível (14,743855° na aproximação amostrada); os cinco matches preliminares não justificam forçar uma ligação.

## Arquivos desta alteração

- `android/src/main/kotlin/com/example/sphere_360/VideoFrameAnalysis.kt`: evidência do gyro, seleção dos endpoints e medição do passe complementar; sem mudança da sincronização ou da seleção original.
- `android/src/main/kotlin/com/example/sphere_360/VideoPoseGraph.kt`: auditoria por tentativa, recuperação temporal ORB/SIFT, matching cross-ring na sobreposição e relatórios.
- `android/src/main/kotlin/com/example/sphere_360/VideoRotationEstimator.kt`: solução numérica de rotação e revalidação do consenso, exclusivos do vídeo.
- `android/src/main/kotlin/com/example/sphere_360/VideoSensorConfidence.kt`: evidência angular local com integração limitada ao intervalo.
- `android/src/main/kotlin/com/example/sphere_360/VideoRotationRefinement.kt`: prior sensorial com confiança local explícita.
- `android/src/main/kotlin/com/example/sphere_360/VideoVisualGeometry.kt`: projeção calibrada para o filtro de sobreposição.
- `android/src/test/kotlin/com/example/sphere_360/VideoPipelineTest.kt`: testes dos novos critérios numéricos e da confiança local.
- `example/integration_test/video_reprocess_test.dart`: preservação dos dados brutos e checagem dos gates de toda aresta recuperada.
- `tool/diagnose_video_pose_gaps.py`: patch aplicado e auditoria ampliada.
- `tool/evaluate_video_pair_geometry.py`: experimento offline de matching e geometria, separado da aceitação Android.

As alterações preexistentes em `docs/video-visual-refinement-results.md`, `example/devtools_options.yaml` e o patch fornecido foram preservadas fora do commit de implementação.

## Evidência offline por ruptura

Estes números são do experimento Python, não da execução Android. `matches` aplica unicidade do descritor de destino, portanto pode ser menor que a contagem preliminar do patch.

| Par | Orientação | Gyro amostrado | ORB único / inliers | Rejeição ORB offline | SIFT inliers / células origem-destino | Resultado SIFT offline |
| --- | ---: | ---: | ---: | --- | ---: | --- |
| 417→418 | 1,201579° | 0,987905° | 71 / 71 | distribuição espacial | 35 / 5-5 | candidato geométrico |
| 428→429 | 1,274032° | 1,344316° | 117 / 116 | passou gates experimentais | 36 / 5-5 | candidato geométrico |
| 1011→1012 | 12,274538° | 3,017372° | 67 / 62 | divergência 9,52° | 24 / 8-8 | divergência 10,35° |
| 1370→1371 | 14,746995° | 14,743855° | 1 / — | poucos matches | 5 / — | poucos matches |
| 1451→1452 | 1,744959° | 1,783387° | 17 / 17 | distribuição espacial | 17 / 4-4 | candidato geométrico |
| 1467→1468 | 2,263424° | 2,326521° | 19 / 19 | distribuição espacial | 22 / 6-6 | candidato geométrico |

Os candidatos SIFT não foram contados como arestas recuperadas nessa tabela. A rejeição exata das tentativas LK no aplicativo deve ser lida em `pairAttemptDiagnostics` da execução Android instrumentada, que separa detecção, status do LK, forward-backward, limites da imagem, RANSAC, distribuição e divergência. A análise por descritores não prova em qual estágio o LK do baseline parou.

## Testes e estado da validação

Passaram 21 testes Kotlin, 68 testes Flutter e a análise estática sem problemas. Também passou a compilação dos scripts Python. A primeira execução Android não completou: o sistema registrou `SwipeUpClean`, sem stacktrace de erro do pipeline. A segunda tentativa recebeu um aviso visível no aplicativo; enquanto o dispositivo permaneceu em Dozing e fora do primeiro plano, ela não forneceu resultado final. Nenhuma dessas interrupções foi interpretada como sucesso ou como validação do panorama.

O teste de integração verifica que `session.json`, `sensors.ndjson`, `video_pts.ndjson` e `camera_frames.ndjson` permanecem byte a byte iguais, além do tamanho e data do MP4. Verifica também todos os gates de cada aresta recuperada, o consenso após reajuste e a rotulagem `sensor_diagnostic` quando o refinamento não é aceito. O comando usa `--no-uninstall`.
