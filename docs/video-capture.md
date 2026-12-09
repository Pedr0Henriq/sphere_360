# Captura contínua no Android

## Auditoria da branch

| Componente anterior | Decisão |
| --- | --- |
| SphereCaptureScreen, SphereCaptureGuide e validação entre alvos | Substituir o fluxo Android por uma única gravação com orientação por anéis. A antiga tela fotográfica foi substituída. Os planejadores e as métricas anteriores servem como referência para os testes. |
| Camera2Controller, backends Flutter/Camera2 e descoberta fotográfica | O fluxo de vídeo usa uma sessão Camera2 de preview e encoder. Foram removidos o controlador JPEG do Android, os dois backends fotográficos Dart, o serviço Camera2 fotográfico e o serviço de leitura ótica usado pelos backends. |
| Sphere360Plugin, Camera2Preview e SphereCameraPermissionService | Reutilizar canal, textura e permissão. |
| RotationStreamHandler e SphereOrientationHistory | Reutilizar o canal de orientação da interface e a interpolação SLERP. Persistir também os eventos do giroscópio com seus timestamps originais. |
| CameraOpticsReader e SphereCameraCalibration | A calibração do JPEG tem dimensões e crop próprios. Para vídeo, usar o resultado Camera2 e o recorte central para o aspect ratio do stream. Registrar a procedência da calibração. |
| CameraGeometry, amostragem Fibonacci e planejadores compact13/structured16 | Reutilizar o eixo óptico −Z e a amostragem da esfera. A topologia do planejamento passa de alvos discretos para anéis e intervalos azimutais únicos. |
| SphereSessionStore e galeria | Usar o mesmo diretório privado de sessões. Preservar leitura e exclusão de sessões antigas. |
| SpherePoseRefiner | O código existente estima rotação relativa por ORB, RANSAC e Wahba, seguido de otimização com regularização dos sensores. O vídeo reutiliza RANSAC e a otimização global e adiciona Lucas–Kanade piramidal e arestas de revisita ORB. |
| SphereReferencePanoramaGenerator, SphereSeamComposer e branch MAX_FEATHER | Reutilizar a projeção, GPano e ICM com wrap horizontal. A análise da POC deve calibrar a operação e os pesos antes de avaliar GraphCut sobre a sequência de vídeo. O compositor de referência usa ganhos escalares, ICM e filtragem de borda. A estratégia legada inclui GraphCut/ICM. A validação de vídeo exclui MAX_FEATHER e preenchimento generativo. |
| SpherePanoramaViewer, galeria e exportação | Conservar a visualização equiretangular e o formato GPano. |

O fluxo anterior abria Camera2 ou o backend Flutter, orientava por alvos e armazenava JPEGs com calibração e quaternion interpolado. O compositor nativo recebe o diretório pelo MethodChannel e executa a projeção e composição em executor próprio. A galeria lista os artefatos desse diretório e abre o visualizador com o panorama final.

## Planejamento e tempos

O modelo de orientação representa o dispositivo no referencial ENU. O eixo óptico traseiro é −Z. A cobertura usa um cone inscrito no campo de visão, aplica margem de orientação e quantiza a volta em intervalos de 4°. O plano inicia no equador, sobe pelos anéis positivos e desce pelos negativos. O número de anéis depende da abertura utilizável após as margens. O mapa representa uma estimativa geométrica de aquisição. A máscara da composição deve ser medida separadamente a partir das imagens efetivamente usadas.

A configuração de vídeo cruza os tamanhos Camera2 de saída MediaCodec, as durações mínimas, os intervalos AE e as capacidades do encoder AVC. As configurações são tentadas em ordem até a sessão de preview e encoder iniciar. O uso da ultrawide é inferido da abertura calculada para o vídeo. A confirmação depende de gravação no aparelho.

A Camera2 garante que a fonte REALTIME usa o relógio dos sensores. A partir da API 33, a saída do encoder solicita TIMESTAMP_BASE_SENSOR. Em versões anteriores, registra-se a origem sem presumir igualdade com os relógios da Camera2. Referências: [CaptureResult](https://developer.android.com/reference/android/hardware/camera2/CaptureResult#SENSOR_TIMESTAMP), [OutputConfiguration](https://developer.android.com/reference/android/hardware/camera2/params/OutputConfiguration#setTimestampBase(int)), [StreamConfigurationMap](https://developer.android.com/reference/android/hardware/camera2/params/StreamConfigurationMap).

## Fluxo implementado

1. `VideoCameraProfiles.kt` obtém as características das câmeras traseiras, incluindo IDs adicionais que aceitam consulta Camera2. Cruza o tamanho para saída PRIVADA, FPS do AE, duração mínima, preview com mesma proporção e AVC em SDR. Prioriza a abertura do vídeo e tenta 4K a 30 FPS dentro dessa preferência.
2. `VideoCaptureController.kt` e `VideoRecording.kt` mantêm um único MP4 sem áudio e gravam NDJSON de exposições, sensores e PTS. O preview usa AE e AWB para convergir. Ao gravar, pede o bloqueio disponível de AE/AWB, congela o foco presente em lentes ajustáveis e desliga zoom eletrônico, EIS e OIS. As respostas da HAL ficam registradas. O plano é recalculado com o primeiro resultado de vídeo e os setores são computados com SLERP no centro aproximado da exposição. Uma cobertura de aquisição completa exige os setores previstos, geometria estável e timestamps associáveis.
3. `VideoFrameAnalysis.kt` decodifica sequencialmente em segundo plano. Avalia luma em 320 × 180, variância do laplaciano, clipping, densidade de cantos e desfoque estimado por velocidade angular e exposição. `VideoKeyframeSelection.kt` combina qualidade e janelas angulares/temporais para formar candidatos e escolhe até 96 fontes por ganho de cobertura estimada. A composição recupera apenas os PTS selecionados num segundo passe. Há um buffer YUV de extração por frame selecionado e as imagens de trabalho ficam em um diretório temporário.
4. `VideoPoseGraph.kt` estima restrições temporais por Lucas–Kanade ida e volta e procura revisitas com ORB entre anéis e voltas. Filtra correspondências por RANSAC e compatibilidade com o sensor. Reutiliza a otimização global de rotações com âncora e regularização por sensores. Registra componentes, erros angulares e residuais em pixels aproximados, aceitação e erro das revisitas. Uma composição exige refinamento aceito e ao menos uma aresta visual de fechamento.
5. `VideoPhotometry.kt` resolve ganhos RGB na rede de sobreposições com rejeição de saturação, discrepância cromática e sobreposições inconsistentes. `VideoPanoramaComposer.kt` aplica esses ganhos antes do ICM, projeta para 2048 × 1024 e combina duas fontes válidas somente em uma banda curta com similaridade RGB. A análise registra a cobertura ponderada por área, o que distingue essa métrica do percentual de pixels dos relatórios antigos.

A API de captura usa `SphereCaptureScreen(onCompleted: ..., onCancelled: ...)`, com `cameraId` opcional. `SphereVideoCaptureService.diagnoseCameras()` consulta a câmera, e o serviço também expõe análise, progresso e cancelamento. `SpherePanoramaService.generate(sessionDirectory: ...)` identifica as sessões de vídeo automaticamente. O Flutter controla somente a sessão, o estado e a UI. O host fica responsável pela navegação e continua podendo usar o visualizador e a galeria. O código nativo existente de iOS e a leitura/composição de sessões fotográficas legadas foram preservados.

## Diagnóstico real do POCO

No POCO X5 Pro 5G conectado, o diagnóstico `adb shell dumpsys media.camera` retornou os seguintes perfis PRIVADOS com duração mínima anunciada de 33.333.333 ns. A duração mínima corresponde a até 30 FPS para o stream individual.

| HAL ID | Lente | Tamanhos anunciados de interesse a 30 FPS | Controles anunciados |
| --- | --- | --- | --- |
| 3 | Ultrawide de 1,66 mm | 3264 × 2448, 3264 × 1836, 2560 × 1440, 1920 × 1080 e 1280 × 720 | Foco fixo, AE/AWB lock, EIS disponível, OIS somente OFF, timestamp REALTIME |
| 4 | Principal lógica de 5,89 mm | 3840 × 2160, 3264 × 2448, 3264 × 1836, 2560 × 1440, 1920 × 1080 e 1280 × 720 | AF contínuo disponível, AE/AWB lock, EIS disponível, OIS somente OFF, timestamp REALTIME |

O ID 3 declara intrínsecos estáticos aproximadamente `[1482, 1482, 1632, 1224, 0]`. O ID lógico 4 declara `cx=cy=0` no dump. O código usa distância focal física e centro do sensor se o ponto principal informado estiver fora do recorte utilizável. A HAL anuncia coeficientes de distorção zero para os dois IDs. Esses valores pertencem à caracterização estática. O relatório por gravação registra intrínsecos, recorte, lente física, EIS/OIS e timestamps observados. A abertura da ultrawide para vídeo, o campo de visão óptico, a cadência real e a relação de PTS precisam da sessão ativa do app.

## Instalar, capturar e coletar

1. Na raiz, instale o APK de depuração preservando os dados com `adb install -r example/build/app/outputs/flutter-apk/app-debug.apk`. Autorize a instalação por USB e confirme o diálogo no POCO, se exibido.
2. Abra o Sphere360 e permita o acesso à câmera. Em **Diagnóstico de câmeras**, selecione o ID 3 e grave de 10 a 15 s. Segure o telefone parado por alguns segundos, gire devagar e salve com **Salvar diagnóstico parcial**. Repita com o ID 4. O relatório identifica a lente selecionada e qualquer fallback para outra configuração.
3. Abra cada sessão na galeria e toque em **Analisar vídeo**. Compare configuração pedida e efetiva, duração dos frames, PTS associados, AE/AWB/foco, clipping, nitidez e estimativa de rotação durante a leitura. Para medir FOV óptico, filme referências estáticas nas bordas do quadro, com posições angulares conhecidas a partir do centro óptico, e confronte a abertura observável com o modelo do recorte.
4. Toque em **Nova panorâmica** e siga todos os anéis, girando devagar em torno do centro da lente. Inclua transições na gravação. Salve ao completar as voltas. Na galeria, toque em **Gerar panorama** e abra o resultado no visualizador. Para testar rejeições, salve uma sessão oscilando sobre a mesma faixa e confira se ela ficou parcial.
5. Liste os IDs e exporte o diretório da aquisição e análise com os comandos abaixo. Use o ID da sessão de vídeo, visível pela ordem de modificação dos diretórios.

```bash
adb shell run-as com.example.sphere_360_example ls -t app_flutter/sphere_360/sessions
mkdir -p ./captura-poco
adb exec-out run-as com.example.sphere_360_example tar -C app_flutter/sphere_360/sessions -cf - ID_DA_SESSAO | tar -C ./captura-poco -xf -
python3 tool/validate_video_session.py ./captura-poco/ID_DA_SESSAO
```

Colete `session.json`, `capture.mp4`, `camera_frames.ndjson`, `sensors.ndjson`, `video_pts.ndjson`, `video_capture_report.json`, `camera_calibration_report.json`, `keyframe_selection_report.json` e `pose_graph_report.json`. A máscara de aquisição fica em `capture_coverage_mask.png`. Após a composição, colete também `panorama.jpg`, `panorama_report.json`, `coverage_mask.png`, `overlap_map.png` e `seam_map.png`. Execute o validador com `--require-panorama` para conferir os artefatos de composição.

## Comparação e limites

Use três sessões da mesma cena, com iluminação, dispositivo, lente, resolução final e posição semelhantes, uma de cada modo. Registre o tempo desde a primeira ação até a captura concluída e o tempo de cada etapa de processamento. Use `--compact13 DIRETÓRIO --structured16 DIRETÓRIO` no validador para conferir a procedência dos dois casos de referência. Inspecione no mesmo visualizador a costura de 0°/360°, linhas verticais, teto, chão, regiões próximas e objetos em movimento. Compare regiões equivalentes para nitidez e continuidade fotométrica. Os dados locais encontrados incluem `guided16`, que é um protocolo diferente de `structured16`. A comparação pareada ainda depende dessas aquisições.

O modelo usa rotação pura e recorte pinhole. O relatório quantifica proxies de motion blur e rolling shutter a partir dos metadados e do giro. Paralaxe por translação e deformação por linha podem deixar resíduos. O clock de encoder em API 24–32 e fontes Camera2 `UNKNOWN` permanecem diagnósticos sem fusão inercial validada. A POC usa uma margem de 12° no cone inscrito. Por isso, a abertura curta do vídeo em 16:9 pode exigir mais anéis. A memória do decoder depende do codec. Os relatórios amostram o heap nativo durante a análise e o teste de longa duração no aparelho ainda é necessário para medir RSS e pressão térmica.

## Resultado desta execução

A suíte Flutter passou com 68 testes, o exemplo passou no teste de entrada da captura, a suíte Kotlin passou com 11 testes e a análise Flutter terminou sem problemas. O APK de depuração compilou. Os casos automatizados exercitam cobertura esférica e periodicidade, movimento repetido, leitura de sessão de vídeo, normalização/SLERP, associação PTS–exposição, seleção sem cobertura duplicada, sentido da rotação estimada e fechamento sintético. Nenhum resultado sintético entra nas métricas de hardware.

O diagnóstico estático da HAL foi coletado no POCO conectado. O Android recusou a instalação por USB com `INSTALL_FAILED_USER_RESTRICTED`. A abertura de sessões, a execução no aparelho e a comparação de qualidade ainda dependem da instalação e das capturas pareadas.

### Reconciliação dos timestamps do MP4

Na sessão real do POCO com 6.801 frames, o MP4 a 90 kHz apresentou diferença acumulada de 7.829 µs em relação aos PTS normalizados do encoder. O maior erro de intervalo foi 110 µs. A análise verifica a contagem, a ordem e a diferença entre os intervalos consecutivos do container e do encoder antes de fazer a associação por índice. O timestamp original de exposição continua sendo a referência para a interpolação inercial. Os relatórios registram a diferença acumulada máxima, o erro máximo de intervalo e associações ausentes. Sessões anteriores podem ser reprocessadas com o MP4 e os metadados existentes.
