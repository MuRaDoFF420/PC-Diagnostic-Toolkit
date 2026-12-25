# PC Diagnostic Toolkit 2.4.0

**[Windows üçün portativ paketi endir (ZIP)](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/download/v2.4.0/PC-Diagnostic-Toolkit-2.4.0-Portable.zip)** · [SHA-256](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/download/v2.4.0/PC-Diagnostic-Toolkit-2.4.0-Portable.zip.sha256) · [Buraxılış qeydləri](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/tag/v2.4.0)

GPU-da FPS ölçün, prosessoru, yaddaşı və diski ayrıca yoxlayın, nəticələri bir hesabatda görün. Azərbaycan dilindəki pəncərə sınaqları ardıcıl idarə edir. Diaqnostika və hesabatlar internetsiz işləyir.

**Windows 10/11 x64.** ZIP-i yazmaq icazəniz olan qovluğa tam çıxarın. İçindəki **`PC Diaqnostika.lnk`** qısayolunu və ya `Diagnostic.cmd` faylını açın. Windows PowerShell 5.1 kifayətdir; PowerShell 7 də dəstəklənir. GitHub-dakı **Code → Download ZIP** mənbə kodunu və testləri verir. Əlavə proqramlar yuxarıdakı portativ paketdədir.

## GPU-da FPS ölçmək

1. Açıq işlərinizi yadda saxlayın, noutbuku elektrik şəbəkəsinə qoşun və hava çıxışlarını açıq saxlayın.
2. **PC Diaqnostika** qısayolunu açın. Açılışda yalnız sensorlar yoxlanır. Administrator icazəsi bəzi sensorlar və əlavə ixraclar üçün lazımdır. İcazə verməsəniz, pəncərə məhdud rejimdə açılır.
3. Standart seçim **GPU · FPS → 1080p → 10 s → Avtomatik**. Windows-un yüksək performans üçün seçdiyi fiziki GPU göstərilir. İstəsəniz, GPU adının yanındakı oxla adapteri dəyişin.
4. **Yük testini başlat** düyməsini basın. Proqram seçilmiş GPU-nu oyatmağa çalışır, temperaturu yenidən oxuyur və şərtlər ödənirsə ölçməyə başlayır. **Dayandır** düyməsi və ya toolkit pəncərəsində **Esc** sınağı kəsir.
5. Sonda HTML hesabatı avtomatik açılır. İlk cədvəldə FPS, yük və temperatur görünür. **Xülasə · Çap / PDF** ilə qısa nəticəni çap edin və ya PDF kimi saxlayın. Daha sonra **Son hesabatı aç** düyməsindən istifadə edə bilərsiniz.

**GPU · görüntü ölçüsü:** 720p (1280×720), **1080p (1920×1080)**, 1440p (2560×1440) və ya **Hər üçü**. Son seçimdə GPU ardıcıl olaraq üç ölçüdə yoxlanır (standart müddətdə 3 × 10 s). Hər ölçünün ayrıca nəticəsi var. Ekranın öz ölçüsü dəyişmir. İlkin ölçmə, proqramların açılması, soyuma və hesabatın hazırlanması əlavə vaxt aparır.

## Doqquz rejim

| Sınaq | Nə yoxlanır |
|---|---|
| **GPU · FPS** | FurMark 2 (Vulkan) və ya daxili DirectCompute səhnəsi. FPS yalnız seçilmiş fiziki GPU-da ölçülür. |
| **GPU + CPU** | Əvvəl GPU, sonra bir CPU hesablama sınağı. **Hər üçü** ilə cəmi dörd yük mərhələsi. |
| **Yalnız CPU** | Prime95 və ya daxili hesablama testi. Yük, tezlik, temperatur və hesablamaların düzgünlüyü. |
| **Video yaddaşı** | memtest_vulkan və ya DirectCompute ilə VRAM-da məlumat yazılır və yoxlanılır. |
| **Operativ yaddaş** | Daxili RAM testi müxtəlif nümunələr yazır və oxunan məlumatlarla müqayisə edir. |
| **Disk · oxuma** | Sağlamlıq və temperatur yoxlamasından sonra DiskSpd mövcud Windows faylını 5 saniyə oxuyur. |
| **Tam diaqnostika** | GPU → VRAM → CPU → RAM → disk. Yalnız GPU mərhələsi hər görüntü ölçüsü üçün təkrarlanır. |
| **Canlı müşahidə** | Mövcud proqramların yaratdığı yük və temperatur, əlavə sınaq olmadan. |
| **İlkin yoxlama** | Avadanlıq, Windows, SMART, batareya və sistem hadisələri, əlavə sınaq olmadan. |

### Sınaq mənbəyi

- **Avtomatik** (`Auto`) uyğun proqramlara üstünlük verir. Məsələn, Prime95 yoxdursa, CPU daxili hesablama testi ilə yoxlanır. Vulkan əlçatan deyilsə, GPU-da DirectCompute seçilə bilər. Keçid yalnız hazırlıq zamanı mümkündür. Başlamış yük təkrarlanmır.
- **Paket proqramları** (`Programs`) seçilmiş planın tələb etdiyi proqramları ilk yükdən əvvəl yoxlayır. Məsələn, **GPU + CPU** üçün həm FurMark 2, həm də Prime95 lazımdır.
- **Daxili** (`BuiltIn`) GPU və VRAM üçün DirectCompute, CPU üçün daxili hesablama testini seçir. RAM həmişə daxili testlə, disk həmişə DiskSpd ilə yoxlanır.

FPS və VRAM üçün Direct3D 11 (feature level 11_0), FurMark 2 və memtest_vulkan üçün əlavə olaraq uyğun Vulkan sürücüsü tələb olunur. Adapter nömrələri proqramdan proqrama dəyişə bilər. Toolkit seçilmiş fiziki cihazı uyğunlaşdırır. GPU əlçatan olmadıqda FPS yükü CPU-ya ötürülmür. CPU sürücü əmrlərini göndərir, sensorları oxuyur və nəticələri emal edir.

### Avtomatik ixraclar və əlavə proqramlar

Portativ ZIP-ə [FurMark 2](https://www.geeks3d.com/furmark/) ([GPU Shark 2](https://www.geeks3d.com/gpushark/) və GPU-Z ilə birlikdə), memtest_vulkan, CrystalDiskInfo və CrystalDiskMark (DiskSpd ilə birlikdə) daxildir. Toolkit ayrıca GPU-Z və DiskSpd nüsxələrini də tanıyır. [Versiyalar, mənbələr və istifadə şərtləri](THIRD-PARTY.md).

**İxrac** seçimi aktivdirsə və administrator icazəsi varsa, mövcud proqramlar ardıcıl işləyir: **CrystalDiskInfo → CPU-Z → GPU-Z**. SMART, prosessor, yaddaş və videokart məlumatları eyni hesabatda birləşdirilir. İlkin fayllar `Manual_Reports` qovluğunda saxlanır. Müşahidə rejimində və ləğvdən sonra yeni ixrac başlamır. İxrac alınmasa, hesabatda səbəb göstərilir.

| Əlavə proqram | Hazırlıq |
|---|---|
| [Prime95](https://www.mersenne.org/download/) | **••• → Prime95 əlavə et / yoxla**. `p95v3019b20.win64.zip` arxivini rəsmi mənbədən endirin və ya yerli ZIP-i seçin. |
| [CPU-Z](https://www.cpuid.com/softwares/cpu-z.html) | **••• → CPU-Z əlavə et / yoxla**. Eyni qayda ilə `cpu-z_3.02.1-en.zip` arxivini seçin. |
| [HWiNFO](https://www.hwinfo.com/download/) | **HWiNFO · aç** portativ və ya quraşdırılmış nüsxəni axtarır. Proqram tapılmasa, mövcud EXE-ni seçin və ya rəsmi Portable ZIP-i `Tools\HWiNFO64` qovluğuna çıxarın. |
| [AIDA64](https://www.aida64.com/downloads) və [OCCT](https://www.ocbase.com/download) | **•••** menyusunda rəsmi səhifələr var. Bu proqramlar əl ilə idarə edilir. Öz hesabatınızı klassik menyuda **[M]** ilə əlavə edə bilərsiniz. |

Prime95 və CPU-Z hazırlığı ZIP-in SHA-256 dəyərini yoxlayır. Mövcud proqram qovluğu qorunur. Hazırlıq sınaq başlatmır. İnternetsiz işləmək üçün istədiyiniz əlavə proqramları əvvəlcədən hazırlayın.

## Başqa kompüterə köçürmək

`PC Diaqnostika.lnk`, `Diagnostic.cmd`, `Diagnostic.ps1`, `Lib`, `Config` və `Tools` eyni qovluqda qalmalıdır. Qısayol yanındakı `Diagnostic.cmd` faylını açır. Windows-un köhnə ünvanı yadda saxlamaması üçün qısayol yalnız oxuma rejimindədir. Arxivdən çıxararkən bu atribut itərsə, proqram ilk açılışda onu bərpa edir. Qısayol silinibsə, `Diagnostic.cmd` faylını açıb **••• → Portativ qısayolu yenilə** seçin. Qısayol proqram qovluğunda yaradılır.

Başqası ilə paylaşmaq üçün təmiz buraxılış ZIP-indən istifadə edin. İşlənmiş nüsxədəki `Reports`, `Backups`, SMART tarixçəsi, test jurnalları və proqram ayarları şəxsi məlumat saxlaya bilər. Yeni versiyanı ayrıca qovluğa çıxarın və köhnə hesabatları saxlayın.

## Klassik menyu

**••• → Klassik menyu** və ya `.\Diagnostic.cmd -Classic`. Bu menyuda yük sınağını **B** ilə təsdiqləyin. Dayandırmaq üçün **Q** və ya **Esc** basın. **[R]** son hesabatı açır.

| Menyu | Yoxlama |
|---|---|
| **[A]** | Avadanlıq, Windows, SMART, batareya və hadisə jurnalı. Əlavə yük yoxdur. |
| **[T]** | Mövcud proqramlar işləyərkən sensorların müşahidəsi. Oyun FPS-i ölçülmür. |
| **[L]** | **[1]** CPU, **[2]** GPU, **[3]** RAM, **[4]** VRAM, **[5]** disk və ya **[6]** GPU → CPU. |
| **[F]** | GPU → VRAM → CPU → RAM → Windows diskinin oxuma sınağı. |
| **[2]**, **[S]**, **[M]** | HWiNFO, əl ilə OCCT sınağı, əlavə hesabatın qoşulması. |
| **[V]**, **[U]** | Rəqəmsal imza və SHA-256 yoxlaması, dəstəklənən proqramların yenilənməsi. Yeniləmə internet tələb edir. |

Yeniləmə zamanı əvvəlki proqram qovluğu, o cümlədən SMART tarixçəsi `Backups\Tools` altında saxlanır. Əsas qovluqdakı `.ini` ayarları yeni nüsxəyə köçürülür. FurMark 2, memtest_vulkan və Prime95 üçün manifestdə konkret versiyanın faylları təsdiqlənib. Onları başqa versiya ilə əl ilə əvəz etdikdə tamlıq yoxlaması sınağı dayandıra bilər.

## Göstəriciləri necə oxumalı

- **FurMark 2** seçilmiş ölçüdə Vulkan pəncərəsi açır. Minimum, orta və maksimum FPS yalnız həmin sınağın nəticə faylından oxunur. Sürücü və proqramın çıxışından asılı olaraq FPS yalnız sonda görünə bilər. Minimum FPS ilə **1% low** ayrı göstəricilərdir.
- **DirectCompute** ekrana çıxarılmayan səhnədə ilk isinmə kadrından sonra tamamlanmış kadrların sayını onların ümumi müddətinə bölür. **1% low** ən gec tamamlanan 1% kadrın orta müddətindən hesablanır. Ən azı 100 kadr tələb olunur.
- Eyni səhnə, görüntü ölçüsü və müddətlə alınan nəticələri müqayisə edin. Oyun FPS-i fərqli ola bilər. Köhnə hesabatlardakı CPU FPS göstəriciləri saxlanılır.
- **Qrafiklər və ölçmələr** bölməsində mərhələni və göstəricini seçin. Qrafik yalnız qeydə alınmış ölçmələri göstərir. İlkin ölçmə və soyuma sınağın ortalamasına daxil edilmir.
- **Prime95** və **memtest_vulkan** üçün yalnız proqramın təsdiqlədiyi yoxlamalar sayılır. Çox qısa müddətdə tamamlanmış hesablama qeydə alınmasa, nəticə **Natamam** kimi göstərilir.
- **Temperatur və yük** təxminən saniyədə bir dəfə oxunur. Maksimum göstərilən nümunələr arasındakı ən yüksək dəyərdir. Çox qısa sıçrayışlar görünməyə bilər. **—** ölçmə olmadığını bildirir.
- **Yaxşı** seçilmiş qısa sınaqda yoxlama meyarlarının ödəndiyini göstərir. Uzunmüddətli sabitliyi təsdiqləmir. Ümumi statusa Windows-un son 90 günlük hadisələri də təsir edir. Məsələn, `Kernel-Power 41` qəfil sönmə və ya yenidən başlama qeydidir, səbəbi təkbaşına müəyyən etmir.

## Sensorlar və təhlükəsizlik

CPU temperaturu görünmürsə, CPU rejimində **Administrator kimi aç** düyməsini basın. Lazım gələrsə, **HWiNFO → Sensors-only → Settings → Shared Memory Support** seçin, sensor pəncərəsini açıq saxlayın və **Sensorları yenilə** düyməsini basın. HWiNFO Free-də bu funksiyanı 12 saatdan sonra yenidən aktivləşdirmək lazım gələ bilər. Toolkit canlı ölçmələri oxuyur; HWiNFO Pro üçün CLI hesabatı tələb etmir.

Uyğun Lenovo modellərində WMI, digər sistemlərdə HWiNFO, LibreHardwareMonitor və OpenHardwareMonitor məlumatlarından istifadə edilə bilər. NVIDIA üçün sürücünün NVML kitabxanası, `nvidia-smi` və Windows WDDM dəstəklənir.

- CPU və RAM sınaqları üçün canlı CPU temperaturu, GPU və VRAM üçün seçilmiş GPU temperaturu, disk üçün Windows diskinin temperaturu tələb olunur. Ümumi ACPI zonası və CPU-Z-nin birdəfəlik ölçməsi yükə icazə vermir.
- Yuxu rejimindəki GPU-nun temperaturu əvvəlcə görünməyə bilər. Proqram seçilmiş adapterdə Direct3D 11 bağlantısını açır və sensoru altı dəfəyədək yoxlayır. Temperatur oxunmasa və ya sürücü bağlantı yaratmasa, GPU və VRAM yüklənmir. Windows-da söndürülmüş cihaz və sürücü parametrləri dəyişdirilmir. Uyğun adapter tapılmayanda pəncərə **İlkin yoxlama** rejimində açılır.
- CPU temperaturu əlçatan olmasa da, GPU sensoru və digər təhlükəsizlik şərtləri qaydasındadırsa **GPU · FPS** işləyir. Pəncərədə CPU daxil olan sınaqlar üçün CPU temperaturu tələb olunur.
- Pəncərədə standart dayandırma hədləri CPU **88 °C**, GPU **80 °C**-dir. Klassik menyunu və ya sınağı birbaşa komanda sətrindən başlatdıqda standart hədlər 92 °C və 85 °C-dir. Digər hədlər: GPU Hot Spot **100 °C**, VRAM **96 °C**, RAM **85 °C**, disk **75 °C**. Diskin oxuma sınağı üçün hədd **65 °C**-dir. Əlavə sensorlara yalnız ölçmə olduqda nəzarət edilir.
- Yük zamanı enerji adapteri ayrıldıqda, izlənən temperatur sensoru itdikdə, kritik həddə çatdıqda və ya hesablama uyğunsuzluğu aşkarlananda sınaq dayandırılır. Sensorların oxunması 4,5 saniyə və ya daha çox çəkərsə, yükə icazə verilmir. Oxuma müddəti `Diagnostic_Telemetry.csv` faylında `SensorReadMs` sütununda göstərilir. Qeyri-sabit sistemdə qızma və donma riski var. BIOS, fan, tezlik və enerji planı parametrləri dəyişdirilmir.
- RAM üçün ən çox 1024 MiB, VRAM üçün ən çox 512 MiB sınaq sahəsi ayrılır. DiskSpd mövcud Windows faylını 5 saniyə yalnız oxuyur (`-w0`, 256 KiB, QD2). Nəticə həmin oxuma sınağına aiddir.
- Avtomatik sınaq və ixrac proqramları ayrı müvəqqəti qovluqlarda, fayl tamlığı və ya istehsalçı imzası yoxlanıldıqdan sonra işə düşür. Toolkit özünün başlatdığı prosesləri nəzarətdə saxlayır. `Tools` daxilindəki EXE və BAT fayllarını birbaşa işə saldıqda toolkit-in temperatur və vaxt hədləri tətbiq edilmir.

## Komanda sətri

Proqram qovluğunda PowerShell açın. Aşağıdakı əmrlər aktiv yük yaratmır:

```powershell
.\Diagnostic.cmd -CreateShortcut
.\Diagnostic.cmd -Gui -Resolution All
.\Diagnostic.cmd -NoElevate -VerifySignatures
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
- `-BenchmarkEngine` və ya `-Engine` — `Auto` (standart), `Programs` və ya `BuiltIn`. Məsələn, `.\Diagnostic.cmd -Gui -GuiMode GPU -Engine Programs` pəncərəni FurMark 2 seçimi ilə açır.
- `-Gui -GuiMode` — pəncərədə əvvəlcədən seçilən rejim: `GPU` (standart), `Performance`, `CPU`, `All`, `Monitor`, `Inventory`, `VRAM`, `RAM`, `Disk`. Yük sınağı yalnız düyməni basdıqda başlayır.
- `-GpuIndex` — **[P]** siyahısındakı DXGI nömrəsi. Avtomatik seçim Windows-un yüksək performans üçün üstünlük verdiyi fiziki GPU-dur. Windows bu məlumatı vermirsə, ən çox ayrılmış video yaddaşı olan adapter seçilir. Əl ilə verilən nömrə üstün tutulur.
- `-CpuLimitC` və `-GpuLimitC` — CPU üçün 60–92 °C, GPU üçün 55–87 °C.
- `-SkipToolExports` — CPU-Z, GPU-Z və CrystalDiskInfo ixraclarını buraxır. `-NoElevate` — `Diagnostic.cmd` administrator icazəsi istəmir. Bəzi sensorlar əlçatmaz qala bilər.

## Hesabatlar və məxfilik

Hər nəticə `Reports\<kompüter>_<tarix_saat>` qovluğundadır. `Diagnostic_Report.html` interaktiv hesabat, `Diagnostic_Summary.txt` qısa xülasə, `Diagnostic_Telemetry.csv` zaman üzrə ölçmələr, `Diagnostic_Components.csv` və `Diagnostic_Data.json` təfərrüatlardır. Mövcud proqram jurnallarına və ixraclara hesabatdan keçmək olur. HTML daxilində də cihaz adı, seriya nömrələri və sistem məlumatları var. Paylaşmazdan əvvəl şəxsi məlumatları yoxlayın.

Saxlanmış nəticədən yeni HTML və TXT yaratmaq üçün `.\Diagnostic.cmd -NoElevate -RebuildReport "Reports\hesabat_qovluğu"` əmrində qovluğun həqiqi adını yazın. Yeni yük testi başlamır.
