**[Portativ ZIP-i endir](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/download/v2.4.0/PC-Diagnostic-Toolkit-2.4.0-Portable.zip)** · [SHA-256](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/releases/download/v2.4.0/PC-Diagnostic-Toolkit-2.4.0-Portable.zip.sha256) · [İstifadə qaydası](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/blob/v2.4.0/README.md)

Windows 10/11 x64 üçün ZIP-i tam çıxarın və içindəki **PC Diaqnostika.lnk** qısayolunu açın. Standart seçim **GPU · FPS → 1080p → 10 s → Avtomatik**. Pəncərə açılarkən yalnız sensorlar yoxlanır.

### Yeniliklər

- **GPU · FPS:** toolkit yüksək performanslı fiziki GPU-nu seçir, yuxu rejimindən oyatmağa çalışır və temperaturu yenidən yoxlayır. 720p, 1080p, 1440p və ya hər üç ölçünü seçin. CPU-ya FPS yükü verilmir.
- **Doqquz rejim:** prosessor, video yaddaşı, operativ yaddaş və disk ayrıca yoxlanır. Tam diaqnostikada mərhələlər ardıcıldır. **Avtomatik**, **Paket proqramları** və **Daxili** seçimləri var.
- **Bir hesabat:** FurMark 2 üçün minimum, orta və maksimum FPS, DirectCompute üçün orta FPS və kifayət qədər kadr olduqda 1% low göstərilir. Hesabatda ölçmə mənbələri, temperatur qrafikləri, ixraclar və çap üçün yığcam xülasə var.
- **Nəzarət:** proqram faylları işə salınmazdan əvvəl yoxlanır. Temperatur həddi, enerji kəsilməsi, sensor itkisi və ya **Dayandır** əmri yükü kəsir. Pəncərənin standart hədləri CPU üçün 88 °C, GPU üçün 80 °C-dir.

### Paket və əlavə proqramlar

ZIP-də [FurMark 2](https://www.geeks3d.com/furmark/) ([GPU Shark 2](https://www.geeks3d.com/gpushark/) və GPU-Z daxil olmaqla), memtest_vulkan, CrystalDiskInfo və CrystalDiskMark (DiskSpd daxil olmaqla) var. [Üçüncü tərəf bildirişləri](https://github.com/MuRaDoFF420/PC-Diagnostic-Toolkit/blob/v2.4.0/THIRD-PARTY.md).

**•••** menyusundan Prime95 və CPU-Z üçün rəsmi və ya yerli ZIP seçə bilərsiniz. Prime95 olmadıqda **Avtomatik** rejim CPU-nu daxili testlə yoxlayır. HWiNFO ayrıca əldə edilir. CPU temperaturu görünmürsə, **Administrator kimi aç** düyməsindən və ya HWiNFO-da **Shared Memory Support** seçimindən istifadə edin.

**Yoxlama sərhədi:** xarici yük proqramlarının idarəsi və hesabatların emalı simulyasiya ilə, GPU seçimi isə real avadanlıqda yük yaratmadan yoxlanıb. Xarici proqramlarla fiziki yük və administrator icazəli canlı ixraclar bu buraxılışın yoxlamasına daxil olmayıb. Qısa sınaq uzunmüddətli sabitliyə zəmanət vermir.
