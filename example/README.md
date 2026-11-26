# sphere_360_example

Demonstrates how to use the sphere_360 plugin.

## Aprimoramento opcional com IA

Inicie o gateway local sem fazer chamadas pagas:

```bash
SPHERE_AI_MOCK=1 python3 backend/server.py
```

Depois, execute o exemplo Android apontando para o gateway:

```bash
flutter run --dart-define=SPHERE_AI_BACKEND_URL=http://10.0.2.2:8787/v1/panorama-enhancements
```

`10.0.2.2` é o host do computador visto pelo emulador Android. Em um aparelho
físico, use o endereço IP da máquina na mesma rede. Para uma chamada real,
execute o backend com `OPENAI_API_KEY` configurada. A chave não deve ser
colocada no Flutter, no Kotlin ou no repositório.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
