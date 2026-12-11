# Reprodução offline do refinamento de poses do vídeo

O reprocessamento grava `pose_graph_replay.json` junto de `pose_graph_report.json` quando o grafo visual está disponível. O arquivo contém apenas os nós sincronizados, as restrições geométricas aceitas, amostras de raios necessárias ao residual, confiança dos sensores e métricas esperadas. Não contém frames ou imagens. Nenhuma aresta, pose, limiar ou condição de aceitação é alterada pela exportação.

Depois de copiar **os dois arquivos da mesma execução** para uma pasta local:

```bash
python3 tool/replay_video_pose_graph.py CAMINHO/pose_graph_replay.json
```

O programa reproduz as três passagens robustas e as 28 varreduras do otimizador, confronta correção máxima, residual antes/depois e IDs dos nós ≥8° com os valores produzidos no Android, e termina com erro se o baseline divergir. Somente após o baseline passar vale executar um contrafactual exploratório:

```bash
python3 tool/replay_video_pose_graph.py CAMINHO/pose_graph_replay.json --reverse-edges
```

O modo inverso não valida o panorama: mede a sensibilidade da otimização à ordem das restrições. Se o reprocessamento não construir um grafo, um arquivo de replay antigo é removido para não ser confundido com a execução atual. O arquivo anterior à mudança não contém as rotações medidas e não permite reprodução fiel. Para testar a sessão real uma vez, é preciso executar esta versão do aplicativo no dispositivo com a sessão salva; não há necessidade de gravar vídeo novo.
