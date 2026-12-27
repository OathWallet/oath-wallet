# Qué ocurrió con Coldcard

Oath Research · September 3, 2026

https://oathwallet.org/es/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: aviso de seguridad de Coldcard — versiones afectadas, alcance de la entropía, versiones corregidas e instrucciones de migración.

El [aviso oficial](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) de Coinkite afirma que el firmware afectado utilizaba una ruta defectuosa para generar semillas. Las semillas de carteras creadas con firmware 4.0.1 a 4.1.9 en dispositivos Mk2 o Mk3 estaban en riesgo, salvo que se hubiera añadido suficiente entropía privada e independiente procedente de dados o que una frase de contraseña BIP39 sólida y única hubiese creado una barrera adicional. El aviso también abarca las semillas generadas en dispositivos Mk4, Mk5 y Q antes de sus versiones corregidas, tanto estándar como Edge. Para esos dispositivos posteriores, Coinkite informó de unos 72 bits de entropía, en lugar de los 128 bits previstos.

El fallo se originó en un firmware publicado en marzo de 2021 y permaneció latente durante años. La protección del hardware funcionó sobre el secreto que recibió; el problema era que el proceso de generación del secreto no aportaba la incertidumbre esperada. Una vez que un atacante podía enumerar semillas plausibles a un coste viable, la cadena de bloques pública ofrecía una prueba de pertenencia perfecta: derivar direcciones, buscar saldos y firmar con cualquier clave recuperada. No hacía falta ningún mensaje de phishing, sesión USB, paquete robado ni acceso físico.

La semilla de una cartera no es segura porque a una persona le parezca aleatoria. Es segura cuando ningún adversario puede distinguir ni enumerar de forma viable las posibilidades subyacentes. Cada bit de entropía duplica el espacio de búsqueda. Pasar de 128 bits a 72 bits no vuelve la semilla «un poco más débil»: elimina 56 duplicaciones sucesivas del trabajo. Un espacio de búsqueda efectivo aún menor convierte una búsqueda astronómicamente imposible en un proyecto de ingeniería.

Las palabras de recuperación siguen siendo sintácticamente válidas. Las direcciones parecen normales. El dispositivo firma con normalidad. Las copias de seguridad se restauran correctamente. Es un fallo silencioso: todos los rituales visibles pueden completarse con éxito cuando la premisa de seguridad ya se ha derrumbado. Precisamente por eso la generación de números aleatorios necesita pruebas deterministas de su interconexión, instrumentación en dispositivos reales en torno a la fuente de entropía y pruebas de publicación que vinculen el código fuente revisado con el firmware distribuido.

## Actualizar el firmware no repara una semilla antigua

El firmware corregido subsana la generación futura de semillas; no puede añadir entropía con carácter retroactivo a una semilla que ya existe. Una cartera restaurada a partir de esa semilla en un dispositivo nuevo sigue bajo el control del mismo secreto vulnerable. Sustituir la carcasa metálica, instalar una aplicación móvil o trasladar las palabras a otra marca no cambia la clave. Los fondos deben transferirse a direcciones derivadas de una semilla recién generada y protegida de forma independiente.

Según lo verificado el 3 de septiembre de 2026, la página de estado de Coldcard indicaba como versiones estándar recomendadas la 5.6.1 para Mk4/Mk5 y la 1.5.1Q para Q. Las versiones mínimas corregidas eran: 4.2.0 o posterior para Mk2/Mk3; 5.6.0 o posterior para Mk4/Mk5 estándar; 1.5.0Q o posterior para Q estándar; 6.6.0X o posterior para Mk4/Mk5 Edge; y 6.6.0QX o posterior para Q Edge. Las ramas de publicación importan: una versión Edge con un número superior no equivale automáticamente a una versión estándar corregida.

### Si es posible que esté afectado

- 

Determine el modelo, la rama de publicación, el firmware que se utilizó al generar la semilla y si se aplica claramente la excepción oficial relativa a dados independientes. Si tiene dudas, considere afectada la semilla.

- 

Siga únicamente las instrucciones oficiales. Abra directamente el aviso de Coldcard y la página sobre el estado de la seguridad, verifique el firmware firmado y los hashes publicados, y rechace toda «ayuda para la migración» no solicitada. Ningún asistente legítimo necesita su frase de recuperación.

- 

Cree una semilla completamente nueva en un entorno corregido. No edite, reordene ni añada palabras a la frase antigua. Una cartera nueva necesita entropía nueva. Si el saldo es considerable, contemple una implementación independiente o una política multifirma bien diseñada, para que la ruta de generación de semillas de un único proveedor no sea la única raíz de confianza.

- 

Verifique la recuperación antes de depositar fondos. Registre la copia de seguridad en privado, recupérela mediante un proceso controlado y confirme la huella digital pública o la dirección de recepción esperadas. Una copia de seguridad que nunca se ha probado no deja de ser una suposición.

- 

Transfiera primero una pequeña cantidad de prueba y, después, el resto. Verifique el destino y la confirmación antes de transferir el saldo completo. Evite improvisar con prisas, pero no confunda un procedimiento sereno con permiso para demorar la migración de una semilla expuesta.

- 

Retire la semilla antigua. Una actualización de firmware y una frase de contraseña sólida añadida con posterioridad no la reparan. Conserve los registros necesarios a efectos fiscales o legales sin mantener copias innecesarias del secreto.

Coinkite afirma que al menos 50 tiradas de dados justas, independientes y privadas, realizadas en el flujo Add Dice Rolls afectado, aportaban por sí solas un mínimo de 128 bits; 99 tiradas o más aportaban unos 256 bits. Las condiciones exactas importan. Si la secuencia se registró, fue observada, estaba sesgada, no era independiente o suscita dudas, no deduzca seguridad del mero recuento. Una frase de contraseña BIP39 sólida y preexistente puede añadir una barrera, pero Coinkite sigue recomendando migrar y no sostiene que una frase de contraseña repare la semilla.

## Cómo protege Oath tus claves

Oath se basa en una arquitectura de custodia diferente: una aplicación para iPhone y iPad cuyo código fuente está disponible, en lugar de un firmante físico dedicado. El [repositorio público](https://github.com/OathWallet/oath-wallet) expone el cliente móvil y las instrucciones de compilación bajo la licencia MIT. El [modelo de seguridad publicado](https://oathwallet.org/data/security-model.json) indica que los secretos de la cartera se almacenan mediante el llavero de iOS dentro del ámbito de la aplicación y con protección exclusiva para ese dispositivo, mientras que la base de datos local conserva referencias opacas en vez de frases de recuperación o claves privadas. Las transacciones se construyen y firman en el dispositivo antes de enviar los datos firmados a la infraestructura de red.

La [documentación de Apple sobre seguridad de la plataforma](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) describe la firma de código obligatoria, los desarrolladores identificados, la revisión automatizada y humana de la App Store, el aislamiento de procesos y la aplicación de firmas en tiempo de ejecución. Su [documentación sobre el llavero](https://support.apple.com/guide/security/secb0694df1a/1/web/1) describe la protección por elemento y la intervención del Secure Enclave en la gestión de claves del llavero. Son controles reales de la plataforma. No equivalen a afirmar que las propias claves privadas de blockchain de Oath sean claves del Secure Enclave, y Oath no lo afirma.

### Registros de versiones

La [página de seguridad](https://oathwallet.org/security) de Oath explica cómo se almacenan las claves y enlaza a los registros de versiones.

Cada revisión indica la versión del código, las pruebas realizadas y sus resultados.

Compara la versión que usas con la que figura en la revisión.

Con Oath, revisas y firmas las transacciones en tu dispositivo.

Continúe con las guías de Oath sobre [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [frases de contraseña BIP39](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [el modelo de seguridad de la autocustodia](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model), y [los controles de código de acceso y privacidad de la aplicación](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Fuentes primarias y técnicas

- 

[Coinkite: aviso de seguridad de Coldcard](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — versiones afectadas, alcance de la entropía, versiones corregidas e instrucciones de migración.

- 

[Coldcard: estado actual de la seguridad](https://coldcard.com/security/status) — versiones actuales, alcance de la validación independiente, limitaciones y estado del informe posterior al incidente.

- 

[Seguridad de las plataformas Apple: seguridad de aplicaciones y firma de código](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — distribución en iOS, aislamiento de procesos y controles de integridad en tiempo de ejecución.
