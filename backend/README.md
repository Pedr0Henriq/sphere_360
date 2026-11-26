# Sphere360 AI enhancement backend

Backend local de prova de conceito. A chave nunca é enviada ao aplicativo.
Configure-a uma vez em `backend/.env`:

```bash
# Se backend/.env ainda não existir, copie backend/.env.example para ele.
# Depois, edite backend/.env e informe OPENAI_API_KEY.
python3 backend/server.py
```

O servidor carrega `backend/.env` automaticamente. Variáveis já definidas no
ambiente do processo têm prioridade sobre o arquivo. O `.env` real é ignorado
pelo Git; não o adicione ao repositório.

O endpoint é `POST /v1/panorama-enhancements`, recebe multipart `image` e
retorna JSON com `image_base64` e metadados. Para testes sem créditos:

Edite `SPHERE_AI_MOCK=1` em `backend/.env` para ligar o modo mock e reinicie o
servidor. Volte para `SPHERE_AI_MOCK=0` para permitir chamadas reais.

Configurações opcionais:

- `SPHERE_AI_HOST` (padrão `0.0.0.0`)
- `SPHERE_AI_PORT` (padrão `8787`)
- `OPENAI_API_URL` (padrão `https://api.openai.com/v1/images/edits`)
- `SPHERE_AI_MAX_BYTES` (padrão 12582912)

O modo mock devolve a imagem recebida após as mesmas validações de entrada.
Ele não chama a OpenAI e não consome créditos.
