# Sphere360

Plugin Flutter para captura guiada e geração offline de panoramas esféricos. A POC Android usa vídeo contínuo e gera JPEG equiretangular 2048 × 1024 com GPano.

Use `SphereCaptureScreen` com callbacks de conclusão e cancelamento. `SpherePanoramaService` executa a composição no dispositivo. O projeto em `example` inclui a captura, a análise de vídeo, a galeria e o visualizador.

Consulte a [arquitetura e o roteiro de validação no Android](docs/video-capture.md) para compilar, diagnosticar câmeras e coletar os artefatos.
