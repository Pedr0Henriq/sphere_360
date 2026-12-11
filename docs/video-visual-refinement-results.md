# Reprocessamento visual de vídeo — 9 de dezembro de 2026

Branch: `feature/video-capture`. Sessão: `1796818633751870_hmbd3t`. Nenhuma captura nova, branch nova ou merge. Captura Camera2, gravação e sincronização temporal foram preservadas.

## Evidência e validação

A sessão original contém 6.801 frames codificados e decodificados, 2.268 análises sincronizadas, 1.035 keyframes e 32 fontes selecionadas. O vídeo é 3264 × 1836, câmera 3, 29,995 FPS, duração 226,701 s. O desvio acumulado entre timelines é 7.829 µs, com erro de intervalo máximo de 110 µs e nenhuma associação ausente.

O bloqueio confundia detecção de loop com aceitação do refinamento. Os nove loops originais coexistiam com nove componentes visuais. O erro caiu de 0,620813° para 0,422842°, mas o código rejeitava toda solução com qualquer correção ≥ 8°. Esse limite permanece inalterado. A nova validação também exige conectividade e melhoria do residual em todos os componentes que possuem arestas.

## Experimento de maior resolução

A primeira avaliação completa com LK 640 × 360 e ORB 1280 × 720 gerou 2.241 arestas: 2.223 temporais, 15 loops, duas cross-ring e uma ponte temporal ORB. O grafo ficou com 41 componentes, portanto houve regressão de conectividade em relação à configuração anterior. O residual caiu de 0,604316° para 0,396112°, mas 682 nós receberam correções ≥ 8°. Máxima: 28,295653°; média: 6,307728°; mediana: 4,593291°; P90: 13,967713°; P95: 15,842035°; P99: 21,421335°.

O pior nó foi 1512, PTS 151184577 µs, anel 4, componente 23. Possuía duas arestas temporais incidentes. Seu residual caiu de 1,294177° para 1,015036°, apesar da correção de 28,295653°. O componente tinha 812 nós, 809 arestas LK, seis loops e uma cross-ring, com residual de 0,672687° para 0,482507°. Isso demonstra que residual relativo menor não garante orientação absoluta confiável. Apenas 49 arestas excediam 1° no residual final, de modo que reponderação robusta das arestas, sozinha, não detectava o acúmulo de viés temporal.

Das 1.337 tentativas cross-ring nessa avaliação, 1.101 não tinham correspondências suficientes e 200 falharam na estimação de rotação. Não houve relaxamento do mínimo de inliers, da razão de inliers ou da divergência visual/inercial para conectar o grafo.

A versão seguinte escala janela/pirâmide LK, amplia a faixa de escalas ORB e inclui tentativa complementar em 320 × 180. O prior sensorial do otimizador de vídeo participa de cada atualização, antes da propagação da próxima aresta. Um teste sintético de 120 nós com viés relativo de 0,5° reproduz a deriva > 8° do prior aplicado apenas ao fim da varredura, e verifica que o prior por atualização reduz esse acúmulo sem imobilizar todas as poses. A validação global continua independente desse teste e mantém o limite de 8°.

## Resultado final do grafo

| Métrica | Anterior | Maior resolução sem matching complementar | Versão final |
| --- | ---: | ---: | ---: |
| Arestas aceitas | 2271 | 2241 | 2281 |
| Arestas temporais LK | 2259 | 2223 | 2261 |
| Cross-ring | 3 | 2 | 3 |
| Loops | 9 | 15 | 17 |
| Componentes | 9 | 41 | 4 |
| Residual antes → depois | 0,620813° → 0,422842° | 0,604316° → 0,396112° | 0,600672° → 0,473866° |
| Máxima correção | não registrada | 28,295653° | 9,429982° |
| Nós com correção ≥ 8° | não registrado | 682 | 7 |

Os componentes finais têm 942, 881, 429 e 16 nós. Todos melhoraram o residual local, mas não existe alinhamento visual global entre eles. Os motivos finais são `disconnected_graph` e `excessive_angular_corrections`. A versão final mantém as três cross-ring; não demonstrou aumento desse tipo de conexão. Foram aceitas 31 arestas LK pelo matching complementar de 320 × 180 e 2 loops ORB nessa resolução. As demais 2230 arestas LK vieram de 640 × 360; 15 loops e as três cross-ring vieram de 1280 × 720.

Correções finais: média 2,050468°, mediana 1,664752°, P90 4,189498°, P95 4,852463°, P99 6,621225°. O pior nó é 1370, PTS 136989088 µs, anel 1, componente 1, com uma única aresta temporal incidente. Os outros seis nós excessivos são 1506–1511, PTS 150584666–151084611 µs, anel 4, componente 2, todos com duas arestas temporais. Os respectivos IDs, PTS, correções e residuais constam integralmente no JSON.

As tentativas em resoluções diferentes contam separadamente: 5372 tentativas finais não são 5372 pares únicos. Os residuais entre versões usam conjuntos diferentes de correspondências e não devem ser interpretados como comparação controlada de erro absoluto. O residual mais baixo da avaliação intermediária coexistia com correções absolutas muito piores.

## Panorama de diagnóstico

A avaliação de maior resolução produziu `panorama.jpg` em 2048 × 1024, com 32 fontes originais, cobertura projetada ponderada de 100%, GPano e aviso explícito de ausência de validação geométrica. O teste de integração e o validador dos artefatos passaram. A inspeção da imagem mostrou descontinuidades grandes em portas, teto, piso e linhas de azulejos. Cobertura completa não representa alinhamento correto. O panorama permanece diagnóstico.

## Planejamento retangular

O experimento em `tool/evaluate_video_rectangular_plan.py` reutiliza matematicamente os semiespaços pinhole de `CameraGeometry`, com orientação do sensor, erosão angular e roll amostrado. Para a calibração desta sessão, três anéis em 0°, ±47,5° cobrem todos os pontos amostrados com margem de 4° e roll −4°, 0°, +4°. Ao testar roll ±90°, a cobertura cai para 96,82% e os polos ficam descobertos. O plano de sete anéis não foi modificado. A redução depende de prova de cobertura contínua, controle de roll e verificação óptica dos intrínsecos, que nesta sessão são estimados pela distância focal física.

## Arquivos modificados

- `android/src/main/kotlin/com/example/sphere_360/VideoFrameAnalysis.kt`: validações indispensáveis, fallback sensorial, resoluções separadas e extração das fontes originais.
- `android/src/main/kotlin/com/example/sphere_360/VideoPoseGraph.kt`: candidatos por categoria, retenção por setor, matching em duas escalas, componentes, robustez e diagnósticos.
- `android/src/main/kotlin/com/example/sphere_360/VideoRefinementValidation.kt`: motivos independentes de rejeição global.
- `android/src/main/kotlin/com/example/sphere_360/VideoVisualGeometry.kt`: raios calibrados e sobreposição retangular ponderada por ângulo sólido.
- `android/src/main/kotlin/com/example/sphere_360/VideoRotationRefinement.kt`: prior sensorial durante cada atualização, exclusivo do vídeo.
- `android/src/main/kotlin/com/example/sphere_360/VideoPanoramaComposer.kt`: identificação do resultado e avisos persistidos.
- `android/src/test/kotlin/com/example/sphere_360/VideoPipelineTest.kt`: regressões de validação, geometria e propagação de viés.
- `example/integration_test/video_reprocess_test.dart`: reprocessamento explícito de sessão existente e verificação dos dois tipos de resultado.
- `example/lib/features/gallery/presentation/session_gallery_screen.dart`: identificação persistente do panorama de diagnóstico.
- `tool/validate_video_session.py`: valida resultados refinados e diagnósticos sem falsificar o status.
- `tool/evaluate_video_rectangular_plan.py`: avaliação offline de planos com campos retangulares.
- `docs/video-capture.md` e este relatório: operação, restrições e resultados.

## Integridade da sessão e incidente do runner

O primeiro `flutter test` terminou com sucesso, mas a opção padrão do runner desinstalou o app e apagou os dados privados antes da exportação. Uma tentativa subsequente falhou por diretório inexistente. O vídeo e todos os metadados indispensáveis já tinham sido exportados. A sessão foi restaurada e os SHA-256 do vídeo e dos sensores foram conferidos no dispositivo e nas cópias locais:

- MP4: `117e29ab492803cd9c25fa34d1ecb0ecc166ee76c8c84e834a9753ca2b2d2557`.
- Sensores: `9ecfe48ac2522b3c5e5af96332cc9b0c205f25fac4e5038745a0dd378950b8e8`.

A máscara de aquisição foi reconstruída pelo algoritmo existente a partir dos setores originais persistidos. O novo comando documentado usa obrigatoriamente `--no-uninstall`. Os relatórios e panoramas posteriores foram exportados antes de substituir a instalação de teste pelo aplicativo normal. Os artefatos locais estão em `tool/output/video-refinement/`, ignorado pelo Git para evitar versionar imagens da sessão.

## Testes e verificações executados

- `flutter test` na raiz: 68 testes passaram.
- `flutter test test` em `example`: um teste passou.
- `flutter analyze`: nenhum problema encontrado.
- `./gradlew :sphere_360:testDebugUnitTest --offline`: 17 testes passaram, incluindo a versão final do código Kotlin.
- `flutter test --no-uninstall integration_test/video_reprocess_test.dart -d 9264b61c --dart-define=VIDEO_SESSION_DIRECTORY=...`: reprocessamento no POCO; verifica imagem, fontes usadas, rotulagem e condição global do grafo.
- `python3 tool/validate_video_session.py DIRETORIO --require-panorama`: verifica metadados originais, artefatos, GPano e distinção entre panorama refinado e diagnóstico.
- `python3 -m py_compile tool/validate_video_session.py tool/evaluate_video_rectangular_plan.py` e `git diff --check`: sem falhas.
- APK normal de depuração compilado para substituir a instalação de teste com `adb install -r`, preservando os dados.

## Limitações restantes

O refinamento global desta sessão continua rejeitado por desconexão e sete correções excessivas. As três arestas cross-ring ainda são insuficientes para redundância entre sete anéis; o aumento de resolução e a ampliação dos candidatos não resolveram essa falta de correspondências. Os frames têm superfícies pouco texturizadas, saturação e reflexos; a hipótese de rotação pura também pode sofrer com paralaxe e rolling shutter. Esses fatores são limitações possíveis, sem atribuir uma causa única sem medição adicional.

O panorama de diagnóstico permite inspeção e reprocessamento, mas contém descontinuidades visíveis. O alinhamento visual final não foi validado por esta entrega. O processamento em maior resolução custa mais tempo; o heap nativo reportado é uma amostra durante análise, não uma medição de RSS ou de pico de todo o pipeline. Não foram alterados os controles de captura nem solicitada nova gravação. Não houve ARCore, posição 3D, MAX_FEATHER ou preenchimento generativo.

## Artefatos e custo do reprocessamento final

O teste final no POCO passou em 6 min 41 s, e o validador dos artefatos terminou sem erros. Foram preservados os mesmos 32 PTS selecionados originalmente. O panorama diagnóstico final ficou byte a byte idêntico ao da avaliação intermediária, apesar das diferentes poses refinadas rejeitadas, confirmando o uso das orientações originais no fallback.

A análise/decodificação passou de 89.799 s para 192.120 s. A extração das fontes originais levou 140.957 s e a composição 63.700 s. Esses tempos são observações das execuções no dispositivo, sem controle de temperatura ou carga. O heap nativo amostrado durante análise foi 116444144 bytes; não representa o pico total do processo.

Artefatos finais: `tool/output/video-refinement/after/panorama.jpg`, `pose_graph_report.json`, `panorama_report.json`, `keyframe_selection_report.json` e `validation.json`. A comparação das três configurações está em `tool/output/video-refinement/comparison.json`.

Na retomada de 11/12/2026, o APK normal foi instalado com `adb install -r`. A instalação terminou com sucesso, e os hashes SHA-256 do vídeo e do panorama permaneceram idênticos antes e depois. A branch continuou sendo `feature/video-capture`, sem criação de branch, troca ou merge.
