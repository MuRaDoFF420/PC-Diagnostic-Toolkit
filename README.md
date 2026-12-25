# PC Diagnostic Toolkit 2.3

**[Tam portativ paketi endir · v2.3.0 (ZIP)](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/download/v2.3.0/PC-Diagnostic-Toolkit-2.3.0-Portable.zip)** · [SHA-256](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/download/v2.3.0/PC-Diagnostic-Toolkit-2.3.0-Portable.zip.sha256)

GitHub-da **Code → Download ZIP** mənbə kodunu və testləri verir. Bu nüsxədə daxili GPU və CPU sınaqları işləyir. HWiNFO, DiskSpd və digər əlavə proqramlar üçün yuxarıdakı tam portativ paketi seçin.

Windows 10/11 üçün portativ, internetsiz diaqnostika. Arxivi tam çıxarın və proqram qovluğundakı **`PC Diaqnostika.lnk`** qısayolunu açın. `Diagnostic.cmd` də eyni pəncərəni açır. Əlavə quraşdırma tələb olunmur. Windows PowerShell 5.1 və PowerShell 7 dəstəklənir. FPS və VRAM sınaqları üçün Direct3D 11 (feature level 11_0) dəstəyi olan fiziki GPU və uyğun sürücü lazımdır.

## GPU-da FPS ölçmək

1. Açıq işlərinizi yadda saxlayın, noutbuku elektrik şəbəkəsinə qoşun və hava çıxışlarını açıq saxlayın.
2. **PC Diaqnostika** qısayolunu açın. Windows icazə istəsə, sensorlara giriş üçün təsdiqləyin. İcazəni rədd etdikdə məhdud rejim açılır. Açılışda yalnız sensorlar yoxlanır. Bir neçə GPU varsa, avtomatik seçilmiş adapteri GPU adının yanındakı oxla dəyişə bilərsiniz.
3. Standart seçim **GPU · FPS → 1080p → 10 s**. **Yük testini başlat** düyməsini basın. Proqram seçilmiş GPU-nu Direct3D 11 vasitəsilə aktivləşdirir və yeni temperatur göstəricisini yoxlayır. Sonra ekranda FPS, yük və temperatur yenilənir. **Dayandır** və ya **Esc** ilə sınağı kəsə bilərsiniz.
4. Sonda HTML hesabatı avtomatik açılır. İlk cədvəldə orta FPS, 1% low, orta yük, orta və maksimum temperatur görünür. **Xülasə · Çap / PDF** yalnız xülasəni çap edir. Sonradan eyni faylı **Son hesabatı aç** düyməsi ilə aça bilərsiniz.

**GPU · görüntü ölçüsü:** 720p (1280×720), **1080p (1920×1080)**, 1440p (2560×1440) və ya **Hər üçü**. Son seçimdə GPU ardıcıl olaraq üç ölçüdə yoxlanır (standart müddətdə 3 × 10 s). Hər ölçünün ayrıca nəticəsi və qrafiki var. İlkin ölçmə, GPU-nun aktivləşməsi və soyuma əlavə vaxt aparır. Ekranın öz ölçüsü dəyişmir.

| Sınaq | Nə yoxlanır |
|---|---|
| **GPU · FPS** | Yalnız seçilmiş GPU-da sınaq səhnəsi. CPU göstəriciləri müşahidə olunur. |
| **GPU + CPU** | Əvvəl seçilmiş GPU ölçüləri, sonra bir CPU hesablama sınağı. **Hər üçü** ilə cəmi dörd yük mərhələsi. |
| **Yalnız CPU** | Hesablamaların düzgünlüyü, yük, tezlik və temperatur. Görüntü ölçüsü bu rejimə təsir etmir. |
| **Tam diaqnostika** | GPU → VRAM → CPU → RAM → Windows diskinin oxuma sınağı. Yalnız GPU mərhələsi hər ölçü üçün təkrarlanır. |
| **Canlı müşahidə** | Mövcud proqramların yaratdığı yük və temperatur, əlavə sınaq olmadan. |
| **İlkin yoxlama** | Avadanlıq, Windows, SMART, batareya və sistem hadisələri, əlavə sınaq olmadan. |

Pəncərədən başladılan yoxlamalarda vaxt qazanmaq üçün əlavə CPU-Z, GPU-Z və CrystalDiskInfo ixracları buraxılır.

## Başqa kompüterə köçürmək

`PC Diaqnostika.lnk`, `Diagnostic.cmd`, `Diagnostic.ps1`, `Lib`, `Config` və `Tools` eyni qovluqda qalmalıdır. Qısayol yanındakı `Diagnostic.cmd` faylını açır. Windows-un köhnə ünvanı yadda saxlamaması üçün qısayol yalnız oxuma rejimindədir. Arxivdən çıxararkən bu atribut itərsə, proqram ilk açılışda onu bərpa edir. Qısayol silinibsə, `Diagnostic.cmd` faylını açıb **••• → Portativ qısayolu yenilə** seçin.

Hesabatların saxlanması üçün qovluğa yazmaq icazəsi lazımdır. Başqası ilə paylaşdığınız nüsxəyə şəxsi `Reports`, `Backups` və `Tools\CrystalDiskInfo\Smart` qovluqlarını daxil etməyin. Əlavə proqramların paylaşma şərtlərini ayrıca yoxlayın.

## Klassik menyu

**••• → Klassik menyu** və ya `.\Diagnostic.cmd -Classic`. Bu menyuda yük sınağını **B** ilə təsdiqləyin. Dayandırmaq üçün **Q** və ya **Esc** basın. **[R]** son hesabatı açır.

| Menyu | Yoxlama |
|---|---|
| **[A]** | Avadanlıq, Windows, SMART, batareya və hadisə jurnalı. Əlavə yük yoxdur. |
| **[T]** | Mövcud proqramlar işləyərkən sensorların müşahidəsi. Oyun FPS-i ölçülmür. |
| **[L]** | **[1]** CPU, **[2]** GPU, **[3]** RAM, **[4]** VRAM, **[5]** disk və ya **[6]** GPU → CPU. |
| **[F]** | GPU → VRAM → CPU → RAM → Windows diskinin oxuma sınağı. |
| **[2]**, **[S]**, **[M]** | HWiNFO, əl ilə OCCT sınağı, əlavə hesabatın qoşulması. |
| **[V]**, **[U]** | Portativ faylların imza yoxlaması, proqramların yenilənməsi. Yeniləmə internet tələb edir. |

## Göstəriciləri necə oxumalı

- **FPS** yalnız seçilmiş fiziki GPU-da, ekrana çıxarılmayan DirectCompute səhnəsində ölçülür. CPU sürücü əmrlərini göndərir, nəticələri yoxlayır və sensorları oxuyur. GPU əlçatan olmayanda səhnə CPU-ya keçirilmir. Nəticə konkret oyunun FPS-i və ya monitorun yenilənmə tezliyi ilə eyni olmaya bilər. Köhnə hesabatlardakı CPU FPS göstəriciləri saxlanılır.
- **Orta FPS** ilk isinmə kadrından sonra tamamlanmış kadrların sayının ölçülmüş ümumi kadr müddətinə nisbətidir. **1% low** ən gec tamamlanan 1% kadrın orta müddətindən hesablanır. Ən azı 100 kadr tələb olunur.
- **Qrafiklər və ölçmələr** bölməsində `FPS` və uyğun mərhələni (məsələn, `GPU · DirectCompute 1440p`) seçin. Qrafik hər ölçmə intervalını ayrıca göstərir. Cədvəldəki orta FPS həmin mərhələnin bütün ölçülmüş kadrları üzrə hesablanır. İlkin ölçmə və soyuma sınağın ortalamasına daxil edilmir.
- **Temperatur və yük** təxminən saniyədə bir dəfə oxunur. Maksimum göstərilən nümunələr arasındakı ən yüksək dəyərdir. Çox qısa sıçrayışlar görünməyə bilər. **—** ölçmə olmadığını bildirir.
- **Yaxşı** seçilmiş qısa sınaqda yoxlama meyarlarının ödəndiyini göstərir. Uzunmüddətli sabitliyi təsdiqləmir. Ümumi statusa Windows-un son 90 günlük hadisələri də təsir edir. Məsələn, `Kernel-Power 41` qəfil sönmə və ya yenidən başlama qeydidir, səbəbi təkbaşına müəyyən etmir.

## Sensorlar və təhlükəsizlik

CPU temperaturu görünmürsə, CPU rejimində **Administrator kimi aç** düyməsini basın. Lazım gələrsə, **••• → HWiNFO sensorlarını aç → Sensors-only → Settings → Shared Memory Support** seçin, HWiNFO sensor pəncərəsini açıq saxlayın və **Sensorları yenilə** düyməsini basın. Uyğun Lenovo modellərində WMI, digər sistemlərdə HWiNFO, LibreHardwareMonitor və OpenHardwareMonitor məlumatlarından istifadə edilə bilər. NVIDIA kartları üçün canlı göstəricilər imkan olduqda sürücünün NVML kitabxanasından birbaşa oxunur. `nvidia-smi` və Windows WDDM də dəstəklənir.

- CPU və RAM sınaqları üçün canlı CPU temperaturu, GPU və VRAM üçün seçilmiş GPU temperaturu, disk üçün Windows diskinin temperaturu tələb olunur. Ümumi ACPI zonası və CPU-Z-nin birdəfəlik ölçməsi yükə icazə vermir.
- Yuxu rejimindəki GPU-nun temperaturu əvvəlcə görünməyə bilər. Proqram seçilmiş adapterdə Direct3D 11 bağlantısını açır və sensoru altı dəfəyədək yoxlayır. Temperatur oxunmasa və ya sürücü bağlantı yaratmasa, GPU və VRAM yüklənmir. Windows-da söndürülmüş cihaz və sürücü parametrləri dəyişdirilmir. Uyğun adapter tapılmayanda pəncərə **İlkin yoxlama** rejimində açılır.
- CPU temperaturu əlçatan olmasa da, GPU sensoru və digər təhlükəsizlik şərtləri qaydasındadırsa **GPU · FPS** işləyir. Pəncərədə CPU daxil olan sınaqlar üçün CPU temperaturu tələb olunur.
- Pəncərədə standart dayandırma hədləri CPU **88 °C**, GPU **80 °C**-dir. Klassik menyunu və ya sınağı birbaşa komanda sətrindən başlatdıqda standart hədlər 92 °C və 85 °C-dir. Digər hədlər: GPU Hot Spot **100 °C**, VRAM **96 °C**, RAM **85 °C**, disk **75 °C**. Diskin oxuma sınağı üçün hədd **65 °C**-dir. Əlavə sensorlara yalnız ölçmə olduqda nəzarət edilir.
- Yük zamanı enerji adapteri ayrıldıqda, izlənən temperatur sensoru itdikdə, kritik həddə çatdıqda və ya hesablama uyğunsuzluğu aşkarlananda sınaq dayandırılır. Sensorların oxunması 4,5 saniyə və ya daha çox çəkərsə, yükə icazə verilmir. Oxuma müddəti `Diagnostic_Telemetry.csv` faylında `SensorReadMs` sütununda göstərilir. Qeyri-sabit sistemdə qızma və donma riski var. BIOS, fan, tezlik və enerji planı parametrləri dəyişdirilmir.
- RAM üçün ən çox 1024 MiB, VRAM üçün ən çox 512 MiB ayrılır. Microsoft imzalı DiskSpd mövcud Windows faylını 5 saniyə yalnız oxuyur (`-w0`). Nəticə həmin oxuma sınağına aiddir.

## Komanda sətri

Proqram qovluğunda PowerShell açın. Aşağıdakı əmrlər aktiv yük yaratmır:

```powershell
.\Diagnostic.cmd -CreateShortcut
.\Diagnostic.cmd -Gui -Resolution All
.\Diagnostic.cmd -CheckSensors
.\Diagnostic.cmd -RunAutoDiag -OpenReport
.\Diagnostic.cmd -LoadTest Monitor -DurationSeconds 30 -OpenReport
```

Yalnız GPU-da 10 saniyəlik FPS ölçməsi üçün birinci, sonra ayrıca CPU yoxlaması da aparmaq üçün ikinci əmri seçin. `-AcceptStress` sınağa açıq razılıq verir:

```powershell
.\Diagnostic.cmd -LoadTest GPU -Resolution 1080p -DurationSeconds 10 -CpuLimitC 88 -GpuLimitC 80 -AcceptStress -OpenReport
.\Diagnostic.cmd -LoadTest Performance -Resolution 1080p -DurationSeconds 10 -CpuLimitC 88 -GpuLimitC 80 -AcceptStress -OpenReport
```

`-LoadTest` üçün `CPU`, `GPU`, `RAM`, `VRAM`, `Disk`, `Performance`, `All`, `Monitor` seçimləri var. `-RunFullDiag` və `-LoadTest All` eyni planı işə salır. Müddət 10–600 saniyədir (pəncərədə standart 10, komanda sətrində 60, disk həmişə 5). İlkin ölçmə və soyuma ayrıca vaxt aparır.

- `-Resolution` — `720p`, `1080p` (standart), `1440p` və ya `All`. `-Resolution All` GPU görüntü ölçülərini, `-LoadTest All` yoxlanacaq komponentləri seçir.
- `-Gui -GuiMode` — pəncərədə əvvəlcədən seçilən rejim: `GPU` (standart), `Performance`, `CPU`, `All`, `Monitor`, `Inventory`. Yük sınağı yalnız düyməni basdıqda başlayır.
- `-GpuIndex` — **[P]** siyahısındakı DXGI nömrəsi. Avtomatik seçim Windows-un yüksək performans üçün üstünlük verdiyi fiziki GPU-dur. Windows bu məlumatı vermirsə, ən çox ayrılmış video yaddaşı olan adapter seçilir. Əl ilə verilən nömrə üstün tutulur.
- `-CpuLimitC` və `-GpuLimitC` — CPU üçün 60–92 °C, GPU üçün 55–87 °C.
- `-SkipToolExports` — CPU-Z, GPU-Z və CrystalDiskInfo ixraclarını buraxır. `-NoElevate` — `Diagnostic.cmd` administrator icazəsi istəmir. Bəzi sensorlar əlçatmaz qala bilər.

Hər nəticə `Reports\<kompüter>_<tarix_saat>` qovluğundadır. `Diagnostic_Report.html` interaktiv hesabat, `Diagnostic_Summary.txt` qısa xülasə, `Diagnostic_Telemetry.csv` zaman üzrə ölçmələr, `Diagnostic_Components.csv` və `Diagnostic_Data.json` təfərrüatlardır. HTML daxilində də cihaz və sistem məlumatları var. Paylaşmazdan əvvəl şəxsi məlumatları yoxlayın.

Saxlanmış nəticədən yeni HTML və TXT yaratmaq üçün `.\Diagnostic.cmd -NoElevate -RebuildReport "Reports\hesabat_qovluğu"` əmrində qovluğun həqiqi adını yazın. Yeni yük testi başlamır.
