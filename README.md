# SkyFly L900 — App Android (APK) e iOS (IPA) para LYZRC L900 / L900 Pro

Aplicativo de pilotagem, telemetria e voo autônomo inspirado na interface do **DJI Fly** (seguindo o manual visual de referência), desenvolvido em **Flutter** com camada de rede **UDP/TCP nativa** (sem DJI Mobile SDK) e **Modo Simulador** integrado.

---

## 1. Arquitetura do Projeto

```text
lib/
├── main.dart
├── core/
│   ├── theme/dji_theme.dart                 # Paleta escura translúcida estilo DJI Fly
│   ├── models/
│   │   ├── drone_telemetry.dart             # Telemetria GPS, H, D, bateria 2S (7.4V), Wi-Fi, atitude
│   │   ├── flight_settings.dart             # Configurações (Safety, Control, Camera, Transmission)
│   │   ├── waypoint_model.dart              # Pontos de rota Waypoints
│   │   └── flight_log.dart                  # Logs de voo e itens do Álbum
│   ├── protocol/
│   │   ├── drone_protocol_adapter.dart      # Interface abstrata isolada (sem DJI SDK)
│   │   ├── l900_protocol_config.dart        # IP, portas UDP/TCP e bytes hexadecimais do L900
│   │   ├── l900_udp_adapter.dart            # Implementação real UDP/TCP 25 Hz + keepalive + vídeo
│   │   └── simulator_drone_adapter.dart     # Simulador completo de física, bateria 2S e RTH
│   └── managers/
│       ├── smart_battery_rth_manager.dart   # Motor preditivo Bateria × Distância × Altura
│       ├── drone_controller.dart            # Orquestrador (loop 25 Hz, Auto-RTH 5s, modos)
│       └── storage_manager.dart             # Logs de voo, Álbum e "Find My Drone"
└── ui/
    ├── screens/
    │   ├── home_screen.dart                 # Tela Inicial (Before You Fly, GO FLY, Simulador/Wi-Fi)
    │   ├── preflight_map_screen.dart        # Mapa Pré-Voo (Fly Spots & Zonas GEO)
    │   ├── flight_hud_screen.dart           # HUD Paisagem estilo DJI Fly
    │   ├── waypoints_map_screen.dart        # Mapa expandido de Waypoints + PiP da câmera
    │   ├── album_screen.dart                # Galeria interna (Tudo / Fotos / Vídeos / Favoritos)
    │   └── profile_screen.dart              # Perfil, Flight Logs e Find My Drone
    └── widgets/
        ├── smart_battery_pill.dart          # Barra de bateria com marcador amarelo de RTH
        ├── virtual_joystick.dart            # Joysticks virtuais (Mode 1, Mode 2, Mode 3)
        ├── minimap_radar_widget.dart        # Minimapa alternável para Radar de Atitude
        ├── settings_drawer.dart             # Menu lateral em 5 abas (Safety..About)
        ├── calibration_dialog.dart          # Guia visual de bússola + Parada de Emergência
        ├── simulated_camera_feed.dart       # Feed real UDP ou câmera sintética 60fps
        └── smart_modes_panel.dart           # Follow Me, Órbita 360°, Headless, Waypoints
```

---

## 2. Como Gerar APK (Android) e IPA (iPhone) no GitHub

Este repositório já inclui o workflow `.github/workflows/build.yml`.
A cada `push` na branch `main` (ou clicando em **Actions → Run workflow** no GitHub):
1. O job **`Build Android APK`** gera o arquivo `app-release.apk`.
2. O job **`Build iOS IPA`** compila em `macos-latest` e empacota o arquivo `SkyFly-L900-iOS.ipa` (pronto para instalar via **AltStore**, **Sideloadly** ou **Xcode**).
3. Ambos ficam disponíveis para download na aba **Actions** do repositório em **Artifacts**.

Para compilar o APK localmente:
```bash
flutter pub get
flutter build apk --release
```

---

## 3. Guia Seguro: Como Confirmar/Ajustar os Pacotes UDP do seu L900 (PCAPdroid + Wireshark)

Como existem pequenas variações de firmware entre lotes do LYZRC L900 / L900 Pro (que usam o app **RX Drone**), siga estes passos **com as hélices removidas**:

1. **Instale o PCAPdroid no Android** (disponível na Play Store / F-Droid, não precisa de root).
2. Conecte o celular na rede Wi-Fi 5G do drone (`LYZRC-L900-5G-xxxx` ou `RX-Drone-xxxx`).
3. Abra o **PCAPdroid**, selecione o app **RX Drone** no filtro de aplicativos e toque em **Ready / Start** para gravar um arquivo `.pcap`.
4. Abra o **RX Drone**, aguarde o vídeo aparecer e execute em sequência (anotando a ordem):
   - Aguarde 5 segundos parado (para identificar o pacote de **keepalive** enviado a cada ~40–50 ms).
   - Mova o stick esquerdo para cima (**Throttle +**).
   - Acione **Decolagem**, **Pouso**, **RTH**, **Foto** e **Vídeo**.
5. Pare a captura no PCAPdroid e abra o `.pcap` no **Wireshark** (PC):
   - Filtre por `udp || tcp`.
   - Veja o **IP do drone** (geralmente `192.168.1.1` ou `172.16.10.1`).
   - Veja a **porta UDP de destino** dos pacotes de 8–11 bytes enviados a cada 40 ms (`controlUdpPort`), a **porta de telemetria** (`telemetryUdpPort`) e a **porta de vídeo** (`videoUdpPort`).
6. Edite apenas o arquivo `lib/core/protocol/l900_protocol_config.dart` (e, se o formato de checksum/bytes mudar, `_transmitControlFrame` e `_parseTelemetryPacket` em `lib/core/protocol/l900_udp_adapter.dart`).
