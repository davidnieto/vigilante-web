# Vigilante de comunidad.tutellus.com

Comprueba cada 5 minutos que la comunidad funciona y avisa en Discord cuando cae, cada hora mientras
sigue caída y cuando se recupera. Se ejecuta en GitHub Actions, fuera del servidor de la comunidad.

## Qué comprueba

| Comprobación | Qué detecta |
|---|---|
| La portada manda al inicio de sesión | servidor caído o error de PHP |
| La página de inicio de sesión carga con su formulario | tema o BuddyBoss rotos |
| La página de registro de alumno carga | plantilla propia rota |
| La API de WordPress responde con el nombre del sitio | base de datos caída |
| La API lista las rutas de LearnDash y BuddyBoss | plugin desactivado tras una actualización |

Cada comprobación se reintenta tres veces antes de darla por fallida. Si la web responde bien pero
alguna página tarda 5 segundos o más en dos medidas seguidas, avisa de que va lenta.

## Configuración

- Secreto `DISCORD_WEBHOOK_URL`: dirección del webhook de Discord.
- Variable `DISCORD_MENTION` (opcional): por ejemplo `<@123456789012345678>` para que el aviso mencione a alguien.

Las comprobaciones están en la lista `CHECKS` de `check.sh`.

## Probar en local

```bash
DRY_RUN=1 STATE_FILE=/tmp/vigilante.env ./check.sh
```

Con `DRY_RUN=1` el aviso se imprime en vez de enviarse.
