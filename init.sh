#!/usr/bin/env bash
set -euo pipefail

### === Configuración por defecto (puedes cambiar estos valores) ===
BASE_DIR="${HOME}/llm-local"
BIN_DIR="${BASE_DIR}/bin"
MODEL_DIR="${BASE_DIR}/modelos/deepseek"
SRC_DIR="${BASE_DIR}/src"

# URL SUGERIDAS (puedes dejar vacías si vas a copiar a mano desde pendrive)
# 1) Binario precompilado de llama.cpp (Linux x86_64). Ajusta a la última release si quieres:
LLAMA_BIN_URL="${LLAMA_BIN_URL:-}"

# 2) Modelo GGUF recomendado (DeepSeek Coder 1.3B Instruct, cuantización Q4_K_M, ~1.2GB)
#    Si tu red bloquea, deja esto vacío y copia el .gguf a mano.
MODEL_URL="${MODEL_URL:-}"

# Nombre de archivo que quedará en disco
LLAMA_BIN_NAME="llama-cli"
MODEL_FILE_NAME="${MODEL_FILE_NAME:-deepseek-coder-1.3b-instruct.Q4_K_M.gguf}"

# Parámetros por defecto para ejecutar
THREADS="$(nproc || echo 4)"
CONTEXT="${CONTEXT:-2048}"
NGL="${NGL:-0}"   # 0 = solo CPU


### === Utilidades ===
need_cmd() {
  command -v "$1" >/dev/null 2>&1 || return 1
}

download() {
  local url="$1" dst="$2"
  if need_cmd curl; then
    echo "Descargando con curl: $url"
    curl -L --fail --retry 3 --retry-delay 2 -o "$dst" "$url"
  elif need_cmd wget; then
    echo "Descargando con wget: $url"
    wget -O "$dst" "$url"
  else
    echo "ERROR: No están disponibles curl ni wget. Instálalos o copia los archivos a mano."
    return 1
  fi
}

mk_layout() {
  mkdir -p "$BIN_DIR" "$MODEL_DIR" "$SRC_DIR"
}

### === Paso 0: Info del sistema (útil para diagnóstico) ===
echo "== Comprobando sistema =="
(lscpu 2>/dev/null | egrep 'Model name|Socket|Core|Thread|Vendor|MHz' || true) || true
echo "RAM:"
(free -h || true) 2>/dev/null || true
echo "Espacio en ${HOME}:"
(df -h "${HOME}" || true) 2>/dev/null || true
echo "GPU NVIDIA:"
(nvidia-smi 2>/dev/null || echo "Sin NVIDIA o sin driver") >/dev/null || true
echo

### === Paso 1: Estructura de carpetas ===
echo "== Creando estructura en ${BASE_DIR} =="
mk_layout

### === Paso 2: Binario de llama.cpp ===
LLAMA_BIN_PATH="${BIN_DIR}/${LLAMA_BIN_NAME}"

if [[ -x "$LLAMA_BIN_PATH" ]]; then
  echo "✓ Binario ya existe: $LLAMA_BIN_PATH"
else
  if [[ -n "$LLAMA_BIN_URL" ]]; then
    echo "== Descargando binario de llama.cpp =="
    TMP_DL="$(mktemp)"
    if download "$LLAMA_BIN_URL" "$TMP_DL"; then
      # Si viene comprimido, intentamos extraer; si es binario directo, lo movemos
      file "$TMP_DL" | grep -qi "executable" && { mv "$TMP_DL" "$LLAMA_BIN_PATH"; chmod +x "$LLAMA_BIN_PATH"; } || {
        # Intento de descomprimir tar/zip
        mkdir -p "${SRC_DIR}/llama-bin"
        if tar -xf "$TMP_DL" -C "${SRC_DIR}/llama-bin" 2>/dev/null || unzip -o "$TMP_DL" -d "${SRC_DIR}/llama-bin" 2>/dev/null; then
          # Busca un ejecutable llamado llama-cli o main en la carpeta extraída
          FOUND="$(find "${SRC_DIR}/llama-bin" -type f -perm -u+x \( -name 'llama-cli' -o -name 'main' \) | head -n1 || true)"
          if [[ -n "$FOUND" ]]; then
            cp "$FOUND" "$LLAMA_BIN_PATH"
            chmod +x "$LLAMA_BIN_PATH"
            echo "✓ Binario instalado en $LLAMA_BIN_PATH"
          else
            echo "No encontré un ejecutable 'llama-cli' en el paquete descargado."
            echo "→ Copia manualmente el binario a ${LLAMA_BIN_PATH}"
          fi
        else
          echo "No pude extraer el archivo descargado. Si era binario, renómbralo a ${LLAMA_BIN_PATH} y hazlo ejecutable."
        fi
        rm -f "$TMP_DL"
      }
    else
      echo "No se pudo descargar el binario. Puedes copiarlo MANUALMENTE (desde pendrive) a:"
      echo "  ${LLAMA_BIN_PATH}"
    fi
  else
    echo "No se configuró LLAMA_BIN_URL. Copia manualmente (desde pendrive) el ejecutable a:"
    echo "  ${LLAMA_BIN_PATH}"
  fi
fi

if [[ -x "$LLAMA_BIN_PATH" ]]; then
  echo "✓ llama.cpp listo: $LLAMA_BIN_PATH"
else
  echo "⚠ Aún no tengo el binario. Sin él no se podrá ejecutar el modelo."
fi

### === Paso 3: Modelo GGUF ===
MODEL_PATH="${MODEL_DIR}/${MODEL_FILE_NAME}"

if [[ -f "$MODEL_PATH" ]]; then
  echo "✓ Modelo ya existe: $MODEL_PATH"
else
  if [[ -n "$MODEL_URL" ]]; then
    echo "== Descargando modelo GGUF =="
    if download "$MODEL_URL" "$MODEL_PATH.part"; then
      mv "$MODEL_PATH.part" "$MODEL_PATH"
      echo "✓ Modelo descargado en: $MODEL_PATH"
    else
      echo "No se pudo descargar el modelo."
      echo "→ Alternativa: copia manualmente el archivo .gguf a ${MODEL_PATH}"
    fi
  else
    echo "No se configuró MODEL_URL."
    echo "→ Copia manualmente el archivo .gguf a:"
    echo "   ${MODEL_PATH}"
  fi
fi

### === Paso 4: Script de ejecución ===
RUN_SH="${BASE_DIR}/run.sh"
cat > "$RUN_SH" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
BASE_DIR="${HOME}/llm-local"
BIN="${BASE_DIR}/bin/llama-cli"
MODEL="${BASE_DIR}/modelos/deepseek/deepseek-coder-1.3b-instruct.Q4_K_M.gguf"
THREADS="${THREADS:-$(nproc || echo 4)}"
CONTEXT="${CONTEXT:-2048}"
NGL="${NGL:-0}"

if [[ ! -x "$BIN" ]]; then
  echo "No encuentro ${BIN}. Asegúrate de haber colocado el binario de llama.cpp."
  exit 1
fi
if [[ ! -f "$MODEL" ]]; then
  echo "No encuentro el modelo en ${MODEL}. Copia el .gguf o ajusta la ruta."
  exit 1
fi

echo "Iniciando chat local (CPU) con ${MODEL} ..."
exec "$BIN" -m "$MODEL" -t "$THREADS" -c "$CONTEXT" -ngl "$NGL" -i \
  -p "Eres un asistente útil. Usuario: Hola, escribe un ejemplo de bucle en Python que sume una lista. Asistente:"
EOF
chmod +x "$RUN_SH"
echo "✓ Lanzador creado: $RUN_SH"

echo
echo "=== TODO LISTO ==="
echo "Si faltó algo por descargar, copia manualmente:"
echo "  - Binario: ${LLAMA_BIN_PATH}"
echo "  - Modelo : ${MODEL_PATH}"
echo
echo "Para arrancar el modelo en modo chat:"
echo "  ${RUN_SH}"
echo
echo "Opcional: puedes exportar variables para ajustar rendimiento, por ejemplo:"
echo "  export CONTEXT=3072  # más contexto (si tienes RAM)"
echo "  export THREADS=$(nproc || echo 4)"
echo "  export NGL=0         # 0=solo CPU"
