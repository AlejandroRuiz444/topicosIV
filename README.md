# bfloat16 Arithmetic Chip with SPI Interface — OpenLane SKY130

## Propósito del módulo

Este proyecto implementa un chip aritmético para operaciones en punto flotante bfloat16 (16 bits) con interfaz de comunicación serial SPI. El chip recibe instrucciones y operandos a través del bus SPI y retorna el valor del acumulador (ACC) luego de cada transferencia de 16 bits.

Las operaciones soportadas son:

| Opcode (bits 7-4) | Operación | Descripción |
|---|---|---|
| `0000` | SUM | `ACC = ACC + operando` |
| `1000` | SUB | `ACC = ACC - operando` |
| `0001` | MPY | `ACC = ACC × operando` |
| `0010` | DIV | `ACC = ACC / operando` |
| `0011` | MAC | `ACC = ACC + A×B` (pares de operandos) |
| `1011` | MAS | `ACC = ACC − A×B` (pares de operandos) |

---

## Interfaz

| Señal | Dirección | Descripción |
|---|---|---|
| `clk`  | Input  | Reloj del sistema |
| `rst`  | Input  | Reset asíncrono activo alto |
| `sck`  | Input  | Reloj SPI (generado por master) |
| `ss`   | Input  | Chip Select activo bajo |
| `mosi` | Input  | Master Out Slave In |
| `miso` | Output | Master In Slave Out — valor del ACC actual |

### Protocolo SPI

- Modo 0 (CPOL=0, CPHA=0), LSB primero, palabras de 16 bits
- Primera palabra = instrucción: `{X[15:8], OP[7:4], ACC_INIT[3:0]}`
- Palabras siguientes = operandos en bfloat16
- MISO siempre retorna el ACC del ciclo anterior (full-duplex)

### Codificación ACC_INIT (bits 3-0 de la instrucción)

| Valor | Acción |
|---|---|
| `0000` | `ACC = 0` |
| `0001` | `ACC = 1.0` (0x3F80) |
| `001x` | No modifica el ACC |

### Ejemplo de transacción SUM

```
MOSI:  0x0000     0x3F80     0x4000     ...
MISO:  ACC_prev   ACC=0      ACC=1.0    ACC=3.0
```

---

## Diagrama de bloques

```
             ┌─────────────────────────────────────────────────┐
  MOSI ─────►│         SPI Slave (spi_slave.v)                 │
  MISO ◄─────│  rx_word, word_done │ tx_data = ACC             │
  SCK  ─────►│                                                 │
  SS   ─────►└──────────────┬──────────────────────────────────┘
                            │ word_done / rx_word
             ┌──────────────▼──────────────────────────────────┐
             │           FSM de Control (chip_top.v)           │
             │                                                 │
             │  S_IDLE → S_WAIT_FIRST → S_WAIT_OP              │
             │               ↓                                 │
             │  ┌────────────┴──────────────────┐              │
             │  │         Decode instrucción     │              │
             │  │  OP[7:4]  ACC_INIT[3:0]       │              │
             │  └────────────┬──────────────────┘              │
             │               ▼                                 │
             │   SUM/SUB ──► fp16sum_res_pipe ──► ACC          │
             │   MPY      ──► fpmul           ──► ACC          │
             │   DIV      ──► fpdiv           ──► ACC          │
             │   MAC/MAS  ──► fpmul → fp16sum_res_pipe → ACC   │
             └─────────────────────────────────────────────────┘
```

## Diagrama de estados FSM

```
        ┌──────────────────────────────────────────────────────────┐
        │                                                          │
   ┌────▼─────┐  ss=0    ┌────────────┐  word_done  ┌──────────┐  │
   │  S_IDLE  ├─────────►│ S_WAIT_    ├────────────►│ S_WAIT_  │  │
   └──────────┘          │  FIRST     │             │  OP      ◄──┤
        ▲                └────────────┘             └──┬───────┘  │
        │ ss=1                                         │          │
        │                                     word_done│          │
        │                               ┌─────────────┘          │
        │                     MAC/MAS   ▼  SUM/SUB/MPY/DIV        │
        │                 ┌──────────────────────────────────┐    │
        │                 │         S_COMPUTE                │    │
        │                 │   (wait for arithmetic ready)    ├────┘
        │                 └──────────────────────────────────┘
        │                         ▲  MAC/MAS mul done
        │                 ┌───────┴───────────┐
        │                 │   S_MAC_CHAIN      │
        │                 │ (mul→addsub chain) │
        └─────────────────┴───────────────────┘
              ss_deasserted (any state)
```

---

## Arquitectura RTL

El diseño se divide en los siguientes módulos:

| Archivo | Función |
|---|---|
| `chip_top.v` | Top: FSM de control + instanciación de unidades |
| `spi_slave.v` | Esclavo SPI modo 0, LSB first, 16 bits |
| `fpmul.v` | Multiplicador bfloat16 (1 ciclo de pipeline) |
| `fp16sum_res_pipe.v` | Sumador/restador bfloat16 (4 etapas de pipeline) |
| `fpdiv.v` | Divisor bfloat16 (iterativo, ~14 ciclos) |
| `fractional_divider.v` | Divisor de fracciones normalizadas (restoring) |
| `exp_mant_logic.v` | Alineación de exponentes y mantisas |
| `op_sign_logic.v` | Lógica de signo y operación efectiva |
| `add_renorm.v` | Renormalización post-suma |
| `leading_zero_norm.v` | Normalización post-resta (leading zeros) |
| `rounder.v` | Redondeo GRS (round-to-nearest-even) |
| `sum_res_pp.v` | Pre-procesamiento de mantisas (shift) |
| `myreg.v` | Registro parametrizable con enable y reset asíncrono |

### Latencias de pipeline

| Operación | Ciclos (sys_clk) |
|---|---|
| SUM / SUB | 4 |
| MPY | 1 |
| DIV | ~14 |
| MAC / MAS | 5 (1 mul + 4 addsub) |

---

## Cobertura de la especificación

### Implementado ✅

- Interfaz SPI completa (MOSI, MISO, SCK, SS), modo 0, LSB first
- Instrucción de 16 bits con campo OP y ACC_INIT
- Operaciones: SUM, SUB, MPY, DIV, MAC, MAS
- Inicialización del ACC (ZERO, ONE, KEEP)
- Retorno del ACC en MISO tras cada palabra recibida
- Manejo de SS deassert para abortar operación en curso

### Pendiente / Limitaciones ⚠️

- No se implementan NaN ni Infinity propagation a través de todas las operaciones
- El chip no soporta operaciones con números subnormales (flush-to-zero implícito)
- La frecuencia máxima de SCK no está especificada formalmente; se asume SCK << clk
- No se implementó la instrucción `KEEP` (001x) para todos los bits del nibble; solo `0010` y `0011` funcionan como keep (por el case default)
- No se realizó síntesis física del nuevo `chip_top` con OpenLane (los reportes STA incluidos corresponden al módulo `mac_mas_top` previo)

---

## Simulación comportamental

La simulación se realizó con Icarus Verilog y GTKWave.

Para ejecutar:

```bash
cd archivos_proyecto
iverilog -o sim/tb_chip_top.vvp \
  rtl/chip_top.v rtl/spi_slave.v rtl/fpmul.v rtl/fp16sum_res_pipe.v \
  rtl/fpdiv.v rtl/fractional_divider.v rtl/add_renorm.v \
  rtl/exp_mant_logic.v rtl/leading_zero_norm.v rtl/myreg.v \
  rtl/op_sign_logic.v rtl/rounder.v rtl/sum_res_pp.v \
  tb/tb_chip_top.v
vvp sim/tb_chip_top.vvp
gtkwave sim/tb_chip_top.vcd
```

### Casos probados

| Test | Operación | Entrada | Resultado esperado |
|---|---|---|---|
| 1 | SUM, ACC=0 | 1.0, 2.0 | 3.0 (0x4040) |
| 2 | SUB, ACC=0 | 1.0 | -1.0 (0xBF80) |
| 3 | MPY, ACC=1 | 2.0 | 2.0 (0x4000) |
| 4 | DIV, ACC=1 | 2.0 | 0.5 (0x3F00) |
| 5 | MAC, ACC=0 | (1.0,2.0)×2 | 4.0 (0x4080) |
| 6 | MAS, ACC=0 | (1.0,2.0) | -2.0 (0xC000) |
| 7 | SUM, ACC keep | 1.0 (sobre -2.0) | -1.0 (0xBF80) |

---

## Flujo de diseño físico (OpenLane / SKY130)

Este reporte corresponde al módulo `mac_mas_top` (subcomponente MAC/MAS).

Etapas: Síntesis → Floorplan → Placement → CTS → Routing → STA → GDS

### Métricas del diseño (mac_mas_top, referencia)

| Métrica | Valor |
|---|---|
| Instancias | 3,128 celdas |
| Área total | 21,205 µm² |
| Potencia total | ~4.6 mW |
| Hold WS (nom_tt) | +0.32 ns ✅ |
| Setup WS (nom_tt) | +3.44 ns ✅ |
| Setup WS (max_ss) | −0.92 ns ❌ |

Las violaciones de setup se presentan únicamente en el corner lento (`max_ss_100C_1v60`). Incrementar el período de reloj a 15 ns resolvería las violaciones en todos los corners.

### Reportes STA

Ubicados en `docs/reports/`.

### Layout

Imágenes del layout en `docs/layout/`.

---

## Vista RTL

Generada con Yosys + netlistsvg. Imágenes en `docs/rtl_view/`.

---

## Herramientas utilizadas

- Verilog HDL
- Icarus Verilog
- GTKWave
- Yosys + netlistsvg
- OpenLane
- OpenROAD
- SKY130 PDK

---

## Autor

**Yesid Alejandro Yela Ruiz**  
Workshop IC Design — Universidad Tecnológica de Pereira  
2026
