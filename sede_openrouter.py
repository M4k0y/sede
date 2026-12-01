"""Encargos de texto con OpenRouter. El proveedor carece de acceso al Vault y a herramientas."""
import json
import os
import re
import stat
import tempfile
import threading
import time
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

BASE = "https://openrouter.ai/api/v1"
DIARIO = 20  # Tope de Sede, compartido por los diez puestos. El proveedor puede aplicar uno menor.
MAX_TEXTO = 2400
TOPE_RESPUESTA = 550
ROLES = {
    "organizador": "Dirección y prioridades", "archivista": "Ingeniería de Makoy",
    "estudio": "Diseño de plugins", "memoria": "Pruebas y revisión de borradores",
    "agencia": "Marketing", "contenido": "Guiones y contenido", "casa": "Casa",
    "empleo": "Revisión de textos genéricos de empleo", "ocio": "Ocio",
    "ideas-dinero": "Validación de ideas",
}
PRUEBA = "Devuelve solo la palabra SEDE_OK."
DUDOSO = re.compile(
    r"(?i)(?:-----BEGIN [^-]+PRIVATE KEY-----|\b(?:sk-[a-z0-9_-]{12,}|gh[pousr]_[a-z0-9_]{12,})\b"
    r"|(?:contraseña|password|api[_ -]?key|secret|token|clave)\s*[:=]\s*\S+"
    r"|[\w.+-]+@[\w.-]+\.[a-z]{2,}|(?<!\w)\d{8}[a-z](?!\w)"
    r"|(?<!\w)(?:\+34\s*)?[6789]\d{2}[ .-]?\d{3}[ .-]?\d{3}(?!\w)"
    r"|\[\[|file://|/(?:Users|home)/[^\s]+)"
)
_guard = threading.Lock()
_cache = None
_confirmados = set()
_sesion_clave = None


class ErrorProveedor(Exception):
    def __init__(self, mensaje, codigo=503):
        super().__init__(mensaje)
        self.codigo = codigo


class SinRedirecciones(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_opener = build_opener(ProxyHandler({}), SinRedirecciones())


def _clave_valida(valor):
    return bool(re.fullmatch(r"sk-or-v1-[a-zA-Z0-9]{20,200}", valor))


def clave(data):
    valor = os.environ.get("OPENROUTER_API_KEY", "").strip()
    if _clave_valida(valor):
        return valor
    archivo = data / "openrouter.key"
    try:
        if archivo.is_symlink() or archivo.stat().st_mode & (stat.S_IRWXG | stat.S_IRWXO):
            return None
        valor = archivo.read_text().strip()
    except (OSError, UnicodeError):
        return None
    return valor if _clave_valida(valor) else None


def guardar_clave(data, valor):
    if not _clave_valida(valor):
        raise ErrorProveedor("Formato de clave de OpenRouter incorrecto.", 400)
    if _clave_valida(os.environ.get("OPENROUTER_API_KEY", "").strip()):
        raise ErrorProveedor("Ya hay una clave configurada mediante el entorno del servidor.", 409)
    temporal = None
    try:
        with tempfile.NamedTemporaryFile(dir=data, prefix=".openrouter-", delete=False,
                                         mode="w", encoding="utf-8") as f:
            temporal = data / os.path.basename(f.name)
            f.write(valor + "\n")
        temporal.replace(data / "openrouter.key")
    except OSError:
        raise ErrorProveedor("No se pudo guardar la clave privada en el Mac.") from None
    finally:
        if temporal is not None:
            temporal.unlink(missing_ok=True)


def pedir(ruta, llave=None, payload=None):
    encabezados = {"Accept": "application/json"}
    if llave:
        encabezados["Authorization"] = "Bearer " + llave
    body = None
    if payload is not None:
        encabezados["Content-Type"] = "application/json"
        body = json.dumps(payload).encode()
    try:
        pedido = Request(BASE + ruta, data=body, headers=encabezados)
        with _opener.open(pedido, timeout=30 if body else 8) as resp:
            limite = 256_000 if body else 4_000_000
            datos = resp.read(limite + 1)
            if len(datos) > limite:
                raise ValueError("respuesta demasiado larga")
            return json.loads(datos)
    except HTTPError as exc:
        mensajes = {
            401: "OpenRouter rechazó la clave. Compruébala en el Mac.",
            402: "OpenRouter rechazó la solicitud por saldo. La Sede no hará otra solicitud hoy.",
            429: "Límite de OpenRouter alcanzado. La Sede no hará otra solicitud hoy.",
        }
        raise ErrorProveedor(mensajes.get(exc.code, "OpenRouter no pudo servir el modelo gratuito."), exc.code) from None
    except (OSError, URLError, ValueError):
        raise ErrorProveedor("No se pudo leer la respuesta de OpenRouter.") from None


def coste_cero(valor):
    try:
        return Decimal(str(valor)) == 0
    except InvalidOperation:
        return False


def gratuitos(datos):
    if not isinstance(datos, dict) or not isinstance(datos.get("data"), list):
        raise ErrorProveedor("El catálogo de OpenRouter no tiene el formato esperado.")
    elegibles = {}
    for item in datos["data"]:
        if not isinstance(item, dict):
            continue
        modelo = item.get("id", "")
        p = item.get("pricing") or {}
        arquitectura = item.get("architecture") or {}
        if (isinstance(modelo, str) and re.fullmatch(r"[a-z0-9_.-]+/[a-z0-9_.-]+:free", modelo)
                and isinstance(p, dict) and "text" in arquitectura.get("input_modalities", [])
                and "text" in arquitectura.get("output_modalities", [])
                and coste_cero(p.get("prompt")) and coste_cero(p.get("completion"))
                and all(coste_cero(v) for v in p.values())):
            elegibles[modelo] = {"id": modelo, "nombre": str(item.get("name") or modelo)[:120]}
    return list(elegibles.values())


def catalogo(refrescar=False):
    global _cache
    with _guard:
        ahora = time.monotonic()
        if _cache is None or refrescar or ahora - _cache[0] > 300:
            _cache = (ahora, gratuitos(pedir("/models")))
        return _cache[1]


def equipo(modelos):
    return {rol: modelo | {"rol": rol, "funcion": ROLES[rol]} for rol, modelo in zip(ROLES, modelos)}


def confirmar_clave(llave):
    global _sesion_clave
    with _guard:
        if llave != _sesion_clave:
            _confirmados.clear()
            _sesion_clave = llave
        return _confirmados.copy()


def marcar_conectado(llave, modelo):
    with _guard:
        if llave == _sesion_clave:
            _confirmados.add(modelo)


def validar_texto(texto):
    if not texto or len(texto) > MAX_TEXTO:
        raise ErrorProveedor(f"Escribe un encargo de entre 1 y {MAX_TEXTO} caracteres.", 400)
    if DUDOSO.search(texto):
        raise ErrorProveedor("Quita los datos personales, claves o enlaces internos del texto.", 400)


def consumo(data):
    hoy = datetime.now(timezone.utc).date().isoformat()
    archivo = data / "openrouter-cuota.json"
    try:
        registro = json.loads(archivo.read_text())
        if not isinstance(registro, dict):
            raise ValueError
        if registro.get("dia") == hoy:
            if not isinstance(registro.get("usadas"), int) or registro["usadas"] < 0:
                raise ValueError
            return registro
    except FileNotFoundError:
        pass
    except (OSError, ValueError):
        raise ErrorProveedor("No se pudo comprobar el contador de cuota. No se enviará el encargo.") from None
    return {"dia": hoy, "usadas": 0, "bloqueada": False}


def guardar_cuota(data, registro):
    archivo = data / "openrouter-cuota.json"
    temporal = data / ".openrouter-cuota.tmp"
    temporal.write_text(json.dumps(registro), encoding="utf-8")
    temporal.replace(archivo)


def completar(llave, modelo, mensaje, *, prueba=False, revision=False):
    # La lista se filtra al asignar la tarea. Se vuelve a validar el modelo ante cada llamada.
    if modelo["id"] not in {m["id"] for m in catalogo()}:
        raise ErrorProveedor("El modelo ya no figura como gratuito.")
    system = ("Ejecuta la prueba de conectividad." if prueba else
              f"Rol: {modelo['funcion']}. Devuelve un borrador de texto en español. "
              "No tienes herramientas ni acceso a archivos. Usa solo lo que se te proporciona. "
              "Distingue hechos y supuestos. No afirmes que has ejecutado acciones.")
    if revision:
        system += " Revisa el borrador recibido y devuelve una versión corregida."
    inicio = time.monotonic()
    data = pedir("/chat/completions", llave, {
        "model": modelo["id"],
        "provider": {"allow_fallbacks": False, "data_collection": "deny",
                     "max_price": {"prompt": 0, "completion": 0, "request": 0}},
        "max_tokens": 32 if prueba else TOPE_RESPUESTA,
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": mensaje}],
    })
    if isinstance(data, dict) and isinstance(data.get("error"), dict):
        code = data["error"].get("code")
        if code in (402, 429, "402", "429"):
            raise ErrorProveedor("Límite de OpenRouter alcanzado. La Sede no hará otra solicitud hoy.", int(code))
        raise ErrorProveedor("OpenRouter devolvió un error para el modelo gratuito.")
    try:
        choice = data["choices"][0]["message"]
        texto = choice["content"]
        if choice.get("tool_calls") or not isinstance(texto, str) or not texto.strip():
            raise ValueError
        uso = data.get("usage") or {}
        if "cost" in uso and not coste_cero(uso["cost"]):
            raise ErrorProveedor("OpenRouter informó de un coste inesperado. Encargos detenidos hoy.", 402)
        if prueba and texto.strip() != "SEDE_OK":
            raise ErrorProveedor("El modelo respondió, pero no completó la prueba de texto.")
        detalle = uso.get("prompt_tokens_details") or {}
        return texto.strip()[:4000], {
            "modelo": modelo["id"], "entrada": uso.get("prompt_tokens"),
            "salida": uso.get("completion_tokens"), "cache_leida": detalle.get("cached_tokens"),
            "duracion_s": round(time.monotonic() - inicio, 2),
        }
    except (KeyError, TypeError, IndexError, ValueError, AttributeError):
        raise ErrorProveedor("El modelo no devolvió un borrador de texto válido.") from None
