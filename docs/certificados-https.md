# Certificados HTTPS del laboratorio

| Campo | Valor |
|---|---|
| Para qué | Que Chrome y Firefox abran `https://phpmyadmin.lab.local` **sin aviso de seguridad**, sin tener un dominio propio |
| Opción en uso | **A · CA local propia** (este documento, secciones 1-4). Sustituye al certificado autofirmado del paso 4.3 de la guía |
| Opción futura | **B · cert-manager** (sección 5): diseño, **no implementado** |
| Validado | Opción A probada **en local el 2026-12-06** (sección 4), también con la CA instalada de verdad y Chrome real (3.1-3.3). En un clúster vivo, pasos 4.3, 7.3 y 7.5 de la [guía](lab-k8s-mariadb-gateway.md) validados el 2026-12-06 (Chrome y Firefox reales sin aviso) |
| Requisito | `openssl` (ya lo usa la guía) y `certutil` del paquete `nss-tools` |

Este documento es la **fuente única** de cómo se crea, se instala, se renueva y se quita la CA local. El certificado de cada sesión se firma en el [paso 4.3 de la guía](lab-k8s-mariadb-gateway.md#4-gateway-api-con-nginx-gateway-fabric).

---

## 1. La idea en dos minutos

**Un certificado es un carné de identidad de una web.** El navegador solo se lo cree si lo ha firmado una "oficina de carnés" en la que confía: una **autoridad de certificación (CA)**.

| Hasta ahora (autofirmado) | Con la opción A (CA local) |
|---|---|
| El Gateway enseña un carné que se ha hecho él mismo | Creas **tu propia oficina de carnés** (la CA), una sola vez, en tu PC |
| El navegador no conoce a quien lo firma y avisa | Le dices a **tus** navegadores que confíen en tu oficina |
| Hay que pulsar "Aceptar el riesgo" | En cada sesión tu oficina firma el carné del Gateway y el navegador lo acepta sin avisar |

Fuera de tu PC el carné sigue sin valer: nadie más confía en tu oficina. Para un laboratorio personal es justo lo que hace falta.

**Por qué no Let's Encrypt (certificados gratuitos y de verdad):** solo firma nombres de un dominio que demuestres que es tuyo. El nombre del CLB (`….elb.amazonaws.com`) es de AWS, no tuyo. Con un dominio propio sería la opción B2 (sección 5).

---

## 2. Cómo está montada la opción A

### 2.1 Las piezas

| Pieza | Archivo | Dónde vive | Quién la ve | Validez |
|---|---|---|---|---|
| Certificado de la CA | `rootCA.pem` | `~/.local/share/lab-k8s-ca/` en tu PC, y copiado en Chrome y Firefox | Público: puede enseñarse sin riesgo | 365 días |
| **Clave privada de la CA** | `rootCA-key.pem` | **Solo** `~/.local/share/lab-k8s-ca/` (carpeta `700`, archivo `600`) | **Solo tú**. Nunca al repositorio, al clúster ni a la nube | La de la CA |
| Certificado del Gateway | `tls.crt` | Secret `lab-gateway-tls` del clúster | Cualquiera que entre al CLB | 7 días |
| Clave del Gateway | `tls.key` | Secret `lab-gateway-tls` del clúster | El clúster | Muere con el clúster |

El repositorio **no guarda ninguna de estas claves** (regla 5 de `CLAUDE.md`). Además, `.gitignore` bloquea `*.key` y `*-key.pem` por si alguna acabara copiada dentro del proyecto por error.

### 2.2 Seguridad: lo importante

Instalar una CA en tu navegador es darle mucho poder: por defecto, podría firmar un carné para **cualquier** web (tu banco, tu correo…) y tu navegador se lo creería. Si alguien robara su clave privada, podría hacerse pasar por esas webs **ante ti**. Por eso la CA se crea con estas protecciones:

| Protección | Qué hace | Cómo está hecha | Comprobado |
|---|---|---|---|
| **Restricción de nombres** | La CA **solo** puede firmar nombres terminados en `lab.local`. Aunque roben la clave, no sirve para suplantar `google.com` ni tu banco | Extensión `nameConstraints=critical,permitted;DNS:lab.local` | `openssl` y Chrome rechazan un certificado de `www.google.com` firmado por la CA; las herramientas de NSS (el motor de Firefox) también. ⚠️ Falta verlo en Firefox (sección 4) |
| **Sin CA intermedias** | La CA no puede crear otras "oficinas" por debajo | `basicConstraints=critical,CA:TRUE,pathlen:0` | `openssl x509 -ext basicConstraints` |
| **Solo para webs** | Los navegadores confían en ella para HTTPS, no para correo ni para firmar programas | `certutil … -t "C,,"` (el primer campo es TLS; los otros dos, vacíos) | `certutil -L` muestra `C,,` |
| **Sin `sudo`** | Se instala solo en Chrome y Firefox de **tu usuario**. El almacén del sistema (el que usan `dnf`, `curl` y el resto de programas) no se toca | `certutil` en `~/.pki/nssdb` (Chrome) y en los perfiles de Firefox | Instalación probada con un `HOME` temporal |
| **Sin datos personales** | El certificado que ve todo Internet a través del CLB no lleva tu nombre | Sujeto `CN=*.lab.local`, sin más campos | `openssl x509 -subject` |
| **Clave del Gateway de corta vida** | Si se filtra la del Secret, caduca en 7 días y solo vale para `*.lab.local` | `-days 7` en el paso 4.3 | `openssl x509 -enddate` |

**Decisiones aceptadas para el laboratorio:**

- **La clave de la CA no tiene contraseña.** Gracias a la restricción de nombres, robarla solo sirve para `*.lab.local`. Si quieres más protección, quita `-nodes` al crear la CA (3.1): `openssl` pedirá una contraseña al crearla y cada vez que firmes en el paso 4.3.
- **La clave del Gateway se guarda sin cifrar en etcd.** El clúster no configura el cifrado de Secrets (`kubeadm` no lo activa por defecto y `scripts/` no lo configura; comprobado con `grep` el 2026-12-06). Es una clave de 7 días que se destruye con el clúster.
- **Nombre `.local`.** Está reservado para mDNS (descubrimiento en la red de casa), pero funciona porque `/etc/hosts` se consulta antes. En tu Fedora, `/etc/nsswitch.conf` dice `hosts: files myhostname mdns4_minimal …` (comprobado el 2026-12-06). Si algún día molesta, la alternativa es `.internal`, el nombre que ICANN reservó para redes privadas.

**Si crees que la clave de la CA se ha filtrado** (copia en un sitio compartido, portátil perdido…): desinstala la CA (3.5) y crea otra (3.4). La vieja deja de valer en tus navegadores en cuanto la quitas.

### 2.3 Por qué `openssl` + `certutil` y no `mkcert`

`mkcert` es la herramienta típica para esto. Se descartó tras probarla (versión `1.4.4` de Fedora, el 2026-12-06):

| Problema | Comprobado |
|---|---|
| No instala la CA en Firefox. Busca los perfiles en `~/.mozilla/firefox`, pero Firefox 161 los guarda en `~/.config/mozilla/firefox`. Aun así, dice "installed in the Firefox and/or Chrome/Chromium trust store" | Prueba con un `HOME` temporal: la CA llegó a Chrome (`~/.pki/nssdb`) y no al perfil de `~/.config/mozilla/firefox` |
| El certificado que firma lleva tu nombre completo y `usuario@equipo`. El CLB lo enseñaría a todo Internet | `openssl x509 -subject` del certificado generado |
| Ese certificado dura 2 años y 3 meses, sin opción para acortarlo | `It will expire on 6 March 2029` |
| Su CA no tiene restricción de nombres: sirve para firmar cualquier web | Se puede evitar con una CA propia, pero entonces mkcert ya no aporta nada |

---

## 3. Ciclo de vida de la CA

> Los bloques usan la variable `LAB_CA`. Si abres otra terminal, defínela de nuevo (3.1, primer bloque). Los comandos valen en `bash` y en `zsh`.

### 3.1 Crear la CA (una vez al año)

Si `~/.local/share/lab-k8s-ca/rootCA.pem` ya existe, **no la crees otra vez**: se perdería la clave de la CA que tienen instalada tus navegadores. Para cambiarla, usa 3.4.
```bash
LAB_CA="$HOME/.local/share/lab-k8s-ca"
```
```bash
mkdir -p "$LAB_CA" && chmod 700 "$LAB_CA"
```
```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
  -subj "/O=Laboratorio dev-k8s/CN=CA local lab.local" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -addext "nameConstraints=critical,permitted;DNS:lab.local" \
  -keyout "$LAB_CA/rootCA-key.pem" -out "$LAB_CA/rootCA.pem"
```
```bash
openssl x509 -in "$LAB_CA/rootCA.pem" -noout -subject -enddate \
  -ext basicConstraints,nameConstraints
```
```bash
ls -l "$LAB_CA"
```
| Esperado (probado el 2026-12-06) |
|---|
| `subject=O=Laboratorio dev-k8s, CN=CA local lab.local`, `notAfter=` dentro de un año, `CA:TRUE, pathlen:0` y `Permitted: DNS:lab.local` |
| `rootCA-key.pem` con permisos `-rw-------` (solo tú) y `rootCA.pem` con `-rw-r--r--` |

### 3.2 Instalar la CA en Chrome y Firefox (una vez, tras crearla)

**Cierra Chrome y Firefox antes.** Instala `certutil` si no lo tienes:
```bash
sudo dnf install nss-tools
```
Chrome (en Linux usa la base de datos de certificados de tu usuario, `~/.pki/nssdb`):
```bash
mkdir -p "$HOME/.pki/nssdb"
```
```bash
[ -f "$HOME/.pki/nssdb/cert9.db" ] || certutil -N -d "sql:$HOME/.pki/nssdb" --empty-password
```
```bash
certutil -A -d "sql:$HOME/.pki/nssdb" -n "CA local lab.local" -t "C,," \
  -i "$LAB_CA/rootCA.pem"
```
Firefox (cada perfil tiene su propia base de datos, `cert9.db`; el bucle instala la CA en todos):
```bash
find "$HOME/.config/mozilla/firefox" "$HOME/.mozilla/firefox" -maxdepth 2 \
  -name cert9.db 2>/dev/null | while read -r db; do
    certutil -A -d "sql:$(dirname "$db")" -n "CA local lab.local" -t "C,," \
      -i "$LAB_CA/rootCA.pem" && echo "Firefox: $(dirname "$db")"
  done
```
Comprobación:
```bash
certutil -L -d "sql:$HOME/.pki/nssdb" | grep "CA local lab.local"
```
| Esperado (probado el 2026-12-06 con un `HOME` temporal) |
|---|
| Firefox: una línea `Firefox: …/<perfil>` por cada perfil con `cert9.db` |
| Chrome: `CA local lab.local   C,,` |

Abre los navegadores de nuevo: solo leen la CA al arrancar.

### 3.3 Probar sin clúster (recomendado, gratis)

Comprueba la CA antes de pagar por el clúster: un servidor HTTPS local en tu PC presenta un certificado firmado por ella.
```bash
TLS_DIR=$(mktemp -d)
```
Ahora ejecuta **solo el comando `openssl`** del [paso 4.3 de la guía](lab-k8s-mariadb-gateway.md#4-gateway-api-con-nginx-gateway-fabric). Después:
```bash
openssl s_server -quiet -www -accept 8443 \
  -cert "$TLS_DIR/tls.crt" -key "$TLS_DIR/tls.key" &
```
```bash
curl -s -o /dev/null -w "%{http_code}\n" --cacert "$LAB_CA/rootCA.pem" \
  --resolve prueba.lab.local:8443:127.0.0.1 https://prueba.lab.local:8443/
```
```bash
CHROME_DIR=$(mktemp -d)
```
```bash
google-chrome --user-data-dir="$CHROME_DIR" \
  --host-resolver-rules="MAP prueba.lab.local 127.0.0.1" \
  https://prueba.lab.local:8443/
```
Cierra esa ventana de Chrome y limpia (el perfil temporal de Chrome ocupa unos 50 MB):
```bash
kill %1; rm -rf "$TLS_DIR" "$CHROME_DIR"
```
| Esperado | Por qué |
|---|---|
| `curl`: `200` | El certificado está bien firmado por tu CA (`--cacert` le dice a `curl` en qué CA confiar, sin tocar el sistema) |
| Chrome: una página de texto de `s_server`, **sin aviso** y con el candado | Chrome confía en la CA instalada en 3.2. `--host-resolver-rules` hace que `prueba.lab.local` vaya a tu PC sin tocar `/etc/hosts` |

Si Chrome avisa con `NET::ERR_CERT_AUTHORITY_INVALID`, la CA no está instalada o Chrome no se reinició (3.2). Firefox no tiene una opción de arranque equivalente para apuntar un nombre a tu PC: se comprueba en el paso 7.5 de la guía.

### 3.4 Renovar la CA (cada año, o si se ha filtrado)

Primero desinstala la vieja (3.5). Luego repite 3.1 y 3.2. Para ver cuándo caduca:
```bash
openssl x509 -in "$HOME/.local/share/lab-k8s-ca/rootCA.pem" -noout -enddate
```

### 3.5 Desinstalar la CA

Cierra Chrome y Firefox antes.
```bash
certutil -D -d "sql:$HOME/.pki/nssdb" -n "CA local lab.local"
```
```bash
find "$HOME/.config/mozilla/firefox" "$HOME/.mozilla/firefox" -maxdepth 2 \
  -name cert9.db 2>/dev/null | while read -r db; do
    certutil -D -d "sql:$(dirname "$db")" -n "CA local lab.local" \
      && echo "Quitada de Firefox: $(dirname "$db")"
  done
```
```bash
rm -rf "$HOME/.local/share/lab-k8s-ca"
```
| Esperado |
|---|
| Una línea `Quitada de Firefox: …` por perfil. `certutil -L -d "sql:$HOME/.pki/nssdb"` ya no muestra `CA local lab.local` |

`scripts/destroy.sh` **no** toca la CA: vive en tu PC y se reutiliza entre despliegues.

---

## 4. Qué se ha validado y qué no

Pruebas del 2026-12-06 en Fedora 44 (OpenSSL 3.5.9, Chrome 158, Firefox 161). Las de la primera tabla se hicieron con `HOME` y perfiles temporales, salvo las tres últimas, hechas en un clúster vivo; las de la segunda, siguiendo 3.1-3.3 en el equipo real.

| Prueba | Resultado |
|---|---|
| Crear la CA (3.1) y firmar `*.lab.local` (comando del paso 4.3) | ✅ `openssl verify` → `OK`. El certificado lleva `CN=*.lab.local`, 7 días, `CA:FALSE`, `serverAuth` |
| La clave coincide con el certificado (lo que comprueba `kubectl create secret tls`) | ✅ Misma clave pública |
| `curl --cacert` contra un servidor local con ese certificado | ✅ `200` |
| Chrome *headless* con la CA en su `nssdb` | ✅ Carga la página |
| Chrome *headless* **sin** la CA | ✅ No carga (falla como debe) |
| Firefox *headless* con la CA en su perfil | ✅ Carga la página (captura de pantalla) |
| Restricción de nombres: certificado de `www.google.com` firmado por la CA, con las mismas extensiones que el bueno | ✅ `openssl` y `curl`: `permitted subtree violation`. ✅ Chrome: `ERR_CERT_INVALID` (`-207`). ✅ `vfychain` y `tstclnt` de NSS lo rechazan |
| Instalar y desinstalar con los comandos de 3.2 y 3.5 | ✅ En un `HOME` temporal, con perfil de Firefox en `~/.config/mozilla/firefox`, ejecutados con `zsh` |
| ⚠️ Firefox ante el certificado de `www.google.com` | Sin comprobar en el navegador: en modo *headless* se queda en la página de error y no hace la captura. Las herramientas de NSS lo rechazan con un mensaje genérico, no el de restricción de nombres. Aun así, el rechazo se debe al nombre: un certificado de `*.lab.local` con las mismas extensiones (e incluso uno con `CA:TRUE`) pasa la misma comprobación |
| Gateway (NGINX) en un clúster vivo con el certificado nuevo (pasos 4.3 y 7.3) | ✅ Validado el 2026-12-06 contra el CLB: `http://` → `301 https://phpmyadmin.lab.local/` y `curl --cacert ~/.local/share/lab-k8s-ca/rootCA.pem` por HTTPS → `200` |
| Renovar el certificado con el Gateway en marcha (repetir 4.3 borrando antes el Secret) | ✅ Validado el 2026-12-06: el Gateway sirve el número de serie nuevo unos 10 s después de crear el Secret, sin reiniciar sus pods. `curl --cacert` → `200`. Durante el hueco entre borrar y crear el Secret, el HTTPS no responde |
| Chrome y Firefox reales contra el CLB (paso 7.5) | ✅ Validado el 2026-12-06: los dos cargan `https://phpmyadmin.lab.local` sin aviso y con el candado |

**En el equipo real (2026-12-06), siguiendo 3.1-3.3:**

| Prueba | Resultado |
|---|---|
| CA creada (3.1) | ✅ Carpeta `drwx------`, clave `-rw-------`, `Permitted: DNS:lab.local`, `CA:TRUE, pathlen:0`, caduca el 2027-12-06 |
| CA instalada (3.2) | ✅ Chrome (`~/.pki/nssdb`) con `C,,` y la misma huella SHA-256 que `rootCA.pem`. Firefox: perfil `default-release` con `C,,` (el perfil sin `cert9.db` no se toca) |
| `curl --cacert` contra el servidor local (3.3) | ✅ `200` |
| Chrome real contra `https://prueba.lab.local:8443/` (3.3) | ✅ Abre sin aviso |
| Firefox real | ✅ Sin aviso y con el candado contra el clúster (paso 7.5, 2026-12-06) |

---

## 5. Opción B: cert-manager (diseño para más adelante)

> ⚠️ **No implementado.** Todo lo de esta sección es un diseño sin probar. Versiones, nombres de campos y consumo de memoria se comprobarán al implementarlo.

### 5.1 Qué es

**cert-manager** es un operador de Kubernetes: un programa que vive en el clúster y hace el trabajo de 4.3 por ti. Tú declaras "quiero un certificado para `*.lab.local`" (recurso `Certificate`) y quién lo firma (recurso `Issuer` o `ClusterIssuer`). cert-manager lo pide, lo guarda en el Secret y **lo renueva solo** antes de que caduque.

Analogía: con A vas tú a la oficina de carnés en cada sesión; con B contratas a un gestor que va por ti y te renueva el carné.

### 5.2 Dos variantes

| | **B1 · cert-manager + tu CA local** | **B2 · cert-manager + Let's Encrypt** |
|---|---|---|
| ¿Necesita dominio? | No | **Sí** |
| ¿Quita el aviso? | Solo en tus navegadores (como A) | En **cualquier** navegador del mundo |
| Quién firma | Una CA **intermedia** creada a partir de tu CA local | Let's Encrypt |
| Cómo demuestra el nombre | No hace falta: la CA es tuya | HTTP-01 (Let's Encrypt visita `http://<nombre>/.well-known/…` a través del CLB, puerto 80) o DNS-01 (cert-manager crea un registro TXT en Route 53; necesario para `*.dominio`) |
| Coste en AWS | 0 | 0 en cert-manager. Lo que cuesta es el dominio y la zona de Route 53 (5.4) |
| Cuándo tiene sentido | Para aprender cert-manager sin dominio | Para probar tu app con HTTPS real o enseñarla a otras personas |

**B1 y la clave de la CA.** cert-manager necesita en el clúster la clave de una CA para firmar. La de tu CA local **no debe salir de tu PC** (2.1). Lo correcto es:

1. Crear una CA **intermedia** firmada por la local, de vida corta (por ejemplo, 30 días). Hereda la restricción de nombres.
2. Darle a cert-manager solo esa intermedia.

Para eso hay que cambiar `pathlen:0` por `pathlen:1` en la CA local (3.1), que hoy prohíbe las intermedias a propósito. Hacerlo supone renovar la CA (3.4).

### 5.3 Qué habría que añadir o cambiar

| Qué | Dónde | Nota |
|---|---|---|
| Chart de cert-manager con versión fijada | `k8s/cert-manager/custom-values.yaml` (cabecera con chart, versión y comando) y la tabla *Versiones y compatibilidad* del README | ⚠️ Versión por decidir. Instalar los CRD con el chart y activar la integración con Gateway API (⚠️ comprobar el nombre del valor en la versión elegida) |
| `ClusterIssuer` | `k8s/cert-manager/cluster-issuer.yaml` | B1: tipo `ca` con el Secret de la intermedia. B2: tipo `acme`, primero contra el servidor de **staging** de Let's Encrypt (sus certificados no valen, pero tiene límites mucho más altos) y después contra el de producción |
| `Certificate` (o anotación en el Gateway) | `k8s/nginx-gateway-fabric/` | Escribe en el mismo Secret `lab-gateway-tls`: `gateway.yaml` no cambia |
| Paso 4.3 de la guía | `docs/lab-k8s-mariadb-gateway.md` | Pasa de "crear el certificado a mano" a "instalar cert-manager y comprobar el `Certificate` en `Ready`" |
| Destrucción | `scripts/k8s-teardown.sh` | cert-manager no crea nada en AWS en B1. En B2 con DNS-01 crea registros TXT en Route 53 y los borra él; ⚠️ si el clúster muere a mitad de una validación, podría quedar uno huérfano (no cuesta, pero hay que limpiarlo) |
| Permisos IAM (solo B2 con DNS-01) | `iam.tf` | Permiso de los workers para cambiar registros solo en la zona del dominio |
| Memoria | Workers `c7i-flex.large` | ⚠️ cert-manager añade 3 pods (controlador, webhook y cainjector). Medir con `kubectl top` antes de darlo por bueno |

### 5.4 B2 y Route 53 (decisión del 2026-12-06: pospuesto hasta tener dominio)

Resumen de lo hablado, para no repetir el análisis:

- **La zona DNS se crea una vez y fuera de este proyecto**, igual que el bucket `devops-myapp-bucket`. Si Terraform la creara y destruyera con el clúster, AWS le daría servidores DNS distintos en cada despliegue y habría que cambiarlos en el registrador del dominio cada vez.
- **Este proyecto solo crearía el registro** `app.<dominio>` → CLB (registro *alias*), con `data "aws_route53_zone"` + `aws_route53_record`. Sería un recurso más de Terraform: hay que actualizar el `63 to add` del README y de la guía.
- **Coste** (⚠️ precios sin comprobar): zona ≈ 0,50 USD/mes, dominio `.com` ≈ 10-15 USD/año. Las consultas a un alias que apunta a un ELB no se cobran.
- ⚠️ Comprobar antes si el plan Free de la cuenta permite crear zonas de Route 53 (el NLB ya estaba bloqueado).
- **Alternativa sin Route 53:** un dominio en otro proveedor DNS con un CNAME `app.<dominio>` → `clb_dns_name`. Hay que actualizarlo cada vez que se recrea el CLB.

### 5.5 Comparación final

| | Autofirmado (antes) | **A · CA local** (ahora) | B1 · cert-manager + CA | B2 · cert-manager + Let's Encrypt |
|---|---|---|---|---|
| Aviso en tu navegador | Sí | **No** | No | No |
| Aviso en otros equipos | Sí | Sí | Sí | **No** |
| Necesita dominio | No | No | No | Sí |
| Preparación única | Ninguna | Crear e instalar la CA (3.1-3.2) | A + CA intermedia | Dominio + zona DNS |
| Trabajo en cada sesión | Comando `openssl` (4.3) | Comando `openssl` (4.3) | Ninguno (lo hace cert-manager) | Ninguno |
| Renovación | Manual (7 días) | Manual (7 días); CA anual | Automática | Automática |
| Piezas nuevas en el clúster | — | — | Chart + 2 manifiestos | Chart + 2 manifiestos (+ IAM con DNS-01) |
| Etiqueta SemVer | — | MENOR | MENOR | MENOR |

**Fuentes:** [OpenSSL `req`](https://docs.openssl.org/3.5/man1/openssl-req/) · [OpenSSL `x509v3_config` (nameConstraints, basicConstraints)](https://docs.openssl.org/3.5/man5/x509v3_config/) · NSS `certutil`: ayuda con `certutil -H` · [Chromium: certificados en Linux](https://chromium.googlesource.com/chromium/src/+/main/docs/linux/cert_management.md) · [cert-manager](https://cert-manager.io/docs/) · [Let's Encrypt: tipos de validación](https://letsencrypt.org/docs/challenge-types/) · [RFC 6762 (`.local`, mDNS)](https://www.rfc-editor.org/rfc/rfc6762)
