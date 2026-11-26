# sphere_360_example

Demonstrates how to use the sphere_360 plugin.

## Aprimoramento opcional com IA

Configure a chave em `backend/.env` (veja `backend/.env.example`) e inicie o
gateway local. Para testar sem chamadas pagas, deixe `SPHERE_AI_MOCK=1` nesse
arquivo:

```bash
python3 backend/server.py
```

No VS Code, selecione `Sphere360 (Android emulator)` ou `Sphere360 (Android
device)` na aba Run and Debug e pressione F5. A configuração do emulador usa
`10.0.2.2`. Para um aparelho físico, ajuste o IP do computador na configuração
`Sphere360 (Android device)`; computador e aparelho devem estar na mesma rede.

O endereço do backend é passado ao Flutter pelo `.vscode/launch.json`. A chave
`OPENAI_API_KEY` fica exclusivamente em `backend/.env`; nunca a coloque no
Flutter, no Kotlin, no `launch.json` ou no repositório.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
