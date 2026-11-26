# Sphere360 AI enhancement backend

Backend local de prova de conceito. A chave nunca é enviada ao aplicativo:

```bash
export OPENAI_API_KEY='sk-...'
python3 backend/server.py
```

O endpoint é `POST /v1/panorama-enhancements`, recebe multipart `image` e
retorna JSON com `image_base64` e metadados. Para testes sem créditos:

```bash
SPHERE_AI_MOCK=1 python3 backend/server.py
```

Configurações opcionais:

- `SPHERE_AI_HOST` (padrão `0.0.0.0`)
- `SPHERE_AI_PORT` (padrão `8787`)
- `OPENAI_API_URL` (padrão `https://api.openai.com/v1/images/edits`)
- `SPHERE_AI_MAX_BYTES` (padrão 12582912)

O modo mock devolve a imagem recebida após as mesmas validações de entrada.
Ele não chama a OpenAI e não consome créditos.
