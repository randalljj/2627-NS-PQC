Timing column: client_ms (ms); slow = more than 100 ms above the row's median

| label | config | n | median | p25 | p75 | p90 | max | slow | retx | ch_bytes | ch_segs | sf_bytes | sf_segs |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| baseline | classical | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 1 | 224 | 1 | 755 (754-756) | 1 |
| baseline | hybrid-only | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1402 | 1 | 1811 (1810-1812) | 2 |
| baseline | hybrid-default | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1458 | 2 | 1811 (1810-1812) | 2 |
| delay25 | classical | 30 | 95.78 | 94.49 | 96.83 | 97.31 | 98.50 | 0 | 0 | 224 | 1 | 755 (754-756) | 1 |
| delay25 | hybrid-only | 30 | 95.52 | 94.17 | 96.20 | 97.69 | 101.01 | 0 | 0 | 1402 | 1 | 1811 (1810-1812) | 2 |
| delay25 | hybrid-default | 30 | 95.34 | 94.20 | 95.78 | 96.85 | 99.01 | 0 | 0 | 1458 | 2 | 1812 (1810-1812) | 2 |
| delay25-closs5 | classical | 100 | 94.00 | 93.04 | 97.22 | 320.01 | 1119.89 | 11 | 8 | 224 | 1 | 755 (754-756) | 1 |
| delay25-closs5 | hybrid-only | 100 | 94.40 | 93.38 | 96.62 | 326.06 | 1349.73 | 13 | 11 | 1402 | 1 | 1811 (1810-1812) | 2 |
| delay25-closs5 | hybrid-default | 100 | 94.83 | 93.81 | 96.70 | 151.35 | 1489.66 | 8 | 10 | 1458 | 2 | 1811 (1809-1812) | 2 |
| delay25-sloss5 | classical | 100 | 95.30 | 93.65 | 98.22 | 153.42 | 1119.48 | 9 | 7 | 224 | 1 | 755 (754-756) | 1 |
| delay25-sloss5 | hybrid-only | 100 | 94.54 | 93.56 | 96.36 | 174.29 | 1126.84 | 10 | 12 | 1402 | 1 | 1811 (1810-1812) | 2 |
| delay25-sloss5 | hybrid-default | 100 | 94.86 | 93.23 | 96.81 | 378.17 | 2124.05 | 11 | 19 | 1458 | 2 | 1811 (1810-1812) | 2 |
| mtu1000 | classical | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 224 | 1 | 755 (754-756) | 1 |
| mtu1000 | hybrid-only | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1402 | 2 | 1810 (1809-1812) | 2 |
| mtu1000 | hybrid-default | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1458 | 2 | 1811 (1810-1812) | 2 |
| mtu1280 | classical | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 1 | 224 | 1 | 755 (754-756) | 1 |
| mtu1280 | hybrid-only | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1402 | 2 | 1812 (1810-1812) | 2 |
| mtu1280 | hybrid-default | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1458 | 2 | 1811 (1810-1812) | 2 |
| mtu576 | classical | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 224 | 1 | 755 (754-756) | 2 |
| mtu576 | hybrid-only | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 1 | 1402 | 3 | 1811 (1810-1812) | 4 |
| mtu576 | hybrid-default | 0 (+30 NA) | NA | NA | NA | NA | NA | 0 | 0 | 1458 | 3 | 1811 (1810-1812) | 4 |

Written: results/summary/client_ms.csv
