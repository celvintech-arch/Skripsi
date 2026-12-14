# BUKU PANDUAN PENGGUNA (USER MANUAL)
## APLIKASI BACKUP DATA OTOMATIS DAN PORTAL ON-DEMAND RETRIEVAL BERBASIS WEB ASP.NET PADA PUSDATIN UNIVERSITAS TARUMANAGARA

---

**Identitas Proyek:**
- **Judul Sistem:** Aplikasi Backup Data Otomatis dan Portal On-Demand Retrieval Berbasis Web ASP.NET pada PUSDATIN UNTAR
- **Penyusun:** Celvin (NIM: 825230066)
- **Program Studi:** Sistem Informasi, Fakultas Teknologi Informasi, Universitas Tarumanagara
- **Mitra Operasional:** Pusat Data dan Sistem Informasi (PUSDATIN) Universitas Tarumanagara
- **Tahun Penyusunan:** 2026
- **Versi Dokumen:** 2.1.0 (Edisi Bahasa Natural & Praktis)

---

## DAFTAR ISI

1. [BAB 1. PENGENALAN SISTEM](#bab-1-pengenalan-sistem)
   - 1.1 Tujuan dan Manfaat Aplikasi
   - 1.2 Apa Saja yang Bisa Dilakukan Aplikasi Ini?
   - 1.3 Cara Kerja Sistem Secara Sederhana
   - 1.4 Data Mahasiswa yang Dikelola
   - 1.5 Jaminan Keamanan dan Keutuhan Data
2. [BAB 2. KEBUTUHAN PENGGUNAAN SISTEM](#bab-2-kebutuhan-penggunaan-sistem)
   - 2.1 Perangkat Komputer dan Peramban Web
   - 2.2 Syarat Jaringan dan Akun Masuk
3. [BAB 3. PANDUAN LENGKAP PENGGUNAAN SISTEM](#bab-3-panduan-lengkap-penggunaan-sistem)
   - 3.1 Panduan Masuk dan Mengenal Menu (Untuk Semua Pengguna)
     - 3.1.1 Langkah-Langkah Masuk (Login) ke Sistem
     - 3.1.2 Mengenal Menu dan Tampilan Atas Layar
   - 3.2 Panduan Khusus untuk Peran Manager (Pimpinan & Pengawasan)
     - 3.2.1 Membaca Layar Dashboard Pemantauan Kondisi Sistem
     - 3.2.2 Memantau Antrean Proses dan Melihat Catatan Riwayat
     - 3.2.3 Melihat Ringkasan Kinerja dan Mengunduh Laporan Resmi (PDF)
   - 3.3 Panduan Khusus untuk Peran Staf Operasional (Pelaksana Tugas)
     - 3.3.1 Menjalankan Backup Manual per Semester (Tahun Akademik)
     - 3.3.2 Mengatur Jadwal Backup Otomatis
     - 3.3.3 Menyamakan Data (Rekonsiliasi) dan Menarik Data per Semester
     - 3.3.4 Mencari dan Memulihkan Data Mahasiswa per NIM (Tarik Data Cepat)
     - 3.3.5 Membuat Berkas Cadangan Fisik (.bak)
     - 3.3.6 Membatalkan Proses yang Sedang Berjalan (Jika Salah Pilih)
4. [BAB 4. PENGELOLAAN PENGGUNA DAN HAK AKSES](#bab-4-pengelolaan-pengguna-dan-hak-akses)
   - 4.1 Perbedaan Wewenang Antara Staf dan Manager
   - 4.2 Cara Menambahkan Pengguna Baru
   - 4.3 Cara Mengubah Peran dan Menonaktifkan Pengguna
   - 4.4 Pengaman Otomatis Agar Sistem Tidak Terkunci
5. [BAB 5. PANDUAN PENANGANAN MASALAH (TROUBLESHOOTING)](#bab-5-panduan-penanganan-masalah-troubleshooting)
   - 5.1 Tabel Masalah yang Sering Ditemui dan Solusi Praktis
   - 5.2 Langkah Penanganan Saat Listrik Padam atau Koneksi Terputus

---

## DAFTAR TABEL
- **Tabel 4.1** Daftar Hak Akses Pengguna Berdasarkan Peran
- **Tabel 5.1** Panduan Penanganan Masalah Cepat

---

## DAFTAR GAMBAR
- **Gambar 3.1** Halaman Masuk (Login) Sistem LINTAR
- **Gambar 3.2** Tata Letak Menu Utama pada Bagian Atas Layar
- **Gambar 3.3** Tampilan Layar Dashboard Pemantauan
- **Gambar 3.4** Tampilan Antrean Proses yang Sedang Berjalan (Progress Bar)
- **Gambar 3.5** Daftar Riwayat Proses yang Telah Selesai
- **Gambar 3.6** Halaman Pengaturan Periode dan Tampilan Ringkasan Laporan
- **Gambar 3.7** Contoh Berkas Laporan Resmi (PDF) Hasil Unduhan
- **Gambar 3.8** Formulir Menjalankan Backup Manual per Semester
- **Gambar 3.9** Layar Pengaturan Jadwal Backup Otomatis
- **Gambar 3.10** Halaman Pengecekan Keselarasan dan Pemulihan per Semester
- **Gambar 3.11** Layar Pencarian dan Pemulihan Data Mahasiswa per NIM
- **Gambar 3.12** Halaman Pembuatan Berkas Cadangan Fisik .bak
- **Gambar 4.1** Formulir Pendaftaran dan Pengaturan Pengguna

---

# BAB 1. PENGENALAN SISTEM

## 1.1 Tujuan dan Manfaat Aplikasi
Aplikasi Backup Data dan Portal Penarikan Data (*On-Demand Retrieval*) berbasis web ini dibuat khusus untuk membantu tim Pusat Data dan Sistem Informasi (PUSDATIN) Universitas Tarumanagara. Aplikasi ini memberikan cara yang praktis dan aman untuk mengarsipkan data perkuliahan mahasiswa lama, sekaligus memudahkan staf menarik kembali data tersebut ke sistem utama kapan pun dibutuhkan oleh pihak fakultas atau program studi.

Hadirnya aplikasi ini memberikan tiga manfaat utama bagi operasional kampus:
- **Menjaga Server Utama Tetap Ringan & Cepat:** Data akademik mahasiswa dari tahun-tahun sebelumnya dapat disalin ke server cadangan secara berkala. Hal ini membuat beban penyimpanan di sistem utama LINTAR menjadi lebih ringan dan kinerjanya tetap cepat saat digunakan mahasiswa aktif.
- **Menarik Data Mahasiswa Lama Kapan Saja (Cepat & Mandiri):** Jika ada mahasiswa lama yang membutuhkan data transkrip nilai, jadwal KRS, atau bukti kehadiran perkuliahan, staf PUSDATIN dapat langsung mencarinya lewat web dan memulihkannya dalam beberapa detik saja, tanpa perlu meminta bantuan programmer atau administrator basis data untuk menulis perintah teknis yang rumit.
- **Layar Pemantauan yang Rapi dan Jelas:** Pimpinan dan staf dapat memantau apakah server cadangan sedang menyala, memeriksa kesamaan jumlah data, serta melihat riwayat pekerjaan yang pernah dilakukan dalam satu layar tampilan yang mudah dipahami.

## 1.2 Apa Saja yang Bisa Dilakukan Aplikasi Ini?
Melalui buku panduan ini, Anda akan mempelajari cara menggunakan fitur-fitur berikut:
1. Melakukan pencadangan (*backup*) data mahasiswa, baik secara langsung untuk satu semester tertentu maupun diatur agar berjalan otomatis setiap malam.
2. Mencari data mahasiswa lama berdasarkan NIM atau Nama, lalu memulihkan seluruh riwayat kuliahnya ke sistem utama.
3. Mengelola empat kelompok data akademik penting: Biodata Mahasiswa, Pendaftaran Semester, KRS, dan Kehadiran Kuliah.
4. Membuat berkas cadangan fisik (`.bak`) yang dapat disimpan ke media penyimpanan cadangan sebagai arsip jangka panjang.
5. Melihat proses penyalinan data secara langsung melalui garis persen (*progress bar*), menelusuri riwayat pekerjaan, dan mengunduh laporan resmi dalam bentuk berkas PDF.
6. Mengatur siapa saja staf yang boleh mengoperasikan atau hanya memantau sistem.

Buku panduan ini ditulis sederhana dengan bahasa sehari-hari agar seluruh staf dan pimpinan dapat mengoperasikan aplikasi dengan mudah tanpa perlu memahami bahasa pemrograman atau kode teknis di balik layar.

## 1.3 Cara Kerja Sistem Secara Sederhana
Aplikasi ini bekerja menggunakan sistem antrean otomatis di latar belakang. Artinya, ketika Anda menekan tombol backup atau memulihkan data, Anda tidak perlu menunggu di depan layar sambil menunggu halaman selesai dimuat. Berikut alur kerjanya:
1. **Pengguna Mengajukan Permintaan:** Staf atau Manager memilih menu yang diinginkan (misalnya backup satu semester atau memulihkan data seorang mahasiswa), lalu menekan tombol konfirmasi.
2. **Sistem Mencatat Antrean:** Permintaan Anda langsung dicatat ke dalam daftar antrean sistem dengan status Menunggu (*WAITING*).
3. **Program Latar Belakang Bekerja:** Program khusus di server cadangan akan mengambil antrean tersebut satu per satu dan mulai menyalin data. Selama proses berjalan, status akan berubah menjadi Sedang Berjalan (*RUNNING*) hingga Selesai (*SUCCESS*).
4. **Hasil Terlihat Nyata:** Anda bisa melihat garis persentase kemajuan data bergerak secara langsung di layar dan memeriksa hasil akhirnya pada daftar riwayat pekerjaan.

## 1.4 Data Mahasiswa yang Dikelola
Sistem mengelola empat kelompok data perkuliahan mahasiswa yang saling terhubung erat:
- **Biodata Mahasiswa (`tbio01`):** Berisi informasi dasar mahasiswa, seperti NIM, nama lengkap, tempat dan tanggal lahir, serta program studi. Data ini merupakan data induk utama yang menjadi pondasi seluruh data lainnya.
- **Pendaftaran Semester / Registrasi (`treg`):** Catatan keaktifan mahasiswa pada setiap semester yang pernah diambil selama masa studi di UNTAR.
- **Kartu Rencana Studi / KRS (`tkrs`):** Daftar mata kuliah dan jumlah SKS yang diambil oleh mahasiswa pada setiap semester.
- **Presensi Perkuliahan (`tabs`):** Catatan kehadiran tatap muka mahasiswa pada setiap jadwal pertemuan kelas perkuliahan.

## 1.5 Jaminan Keamanan dan Keutuhan Data
Sistem ini dibangun dengan prinsip utama keselamatan data (*data safety first*) agar tidak menimbulkan kesalahan pada data perkuliahan:
- **Pencadangan Bersifat Aman:** Proses backup hanya menyalin data dari sistem utama ke server cadangan. Sistem sama sekali tidak pernah menghapus data apa pun dari sistem utama LINTAR.
- **Pemulihan Cerdas Tanpa Menimpa:** Saat data lama dipulihkan kembali ke sistem utama, sistem hanya memasukkan data yang memang belum ada di sistem utama. Jika data tersebut sudah tercatat, sistem akan melewatinya secara otomatis sehingga data yang ada tidak tertimpa atau rusak.
- **Data Induk Selalu Lengkap:** Agar data KRS, registrasi, dan kehadiran tidak berdiri sendiri tanpa pemilik, sistem secara otomatis mewajibkan data Biodata Mahasiswa ikut disertakan saat mencadangkan data. Dengan begitu, data selalu utuh dan memiliki keterikatan yang benar.

---

# BAB 2. KEBUTUHAN PENGGUNAAN SISTEM

## 2.1 Perangkat Komputer dan Peramban Web
Untuk membuka dan menggunakan aplikasi ini, Anda cukup menggunakan komputer kerja atau laptop kantor yang terhubung dengan salah satu aplikasi peramban web (*browser*) berikut:
- Google Chrome versi 110 ke atas (Sangat Disarankan).
- Microsoft Edge versi 110 ke atas.
- Mozilla Firefox versi 110 ke atas.

Layar monitor disarankan memiliki resolusi minimal **1366 x 768 piksel** (resolusi layar laptop standar) agar seluruh tabel, grafik perbandingan data, dan tombol navigasi dapat terlihat luas dan nyaman digunakan.

## 2.2 Syarat Jaringan dan Akun Masuk
Sebelum menggunakan aplikasi, pastikan dua hal berikut terpenuhi:
- **Koneksi Jaringan Kampus:** Komputer Anda harus terhubung ke jaringan kabel (LAN) kantor atau Wi-Fi resmi kampus UNTAR. Jika bekerja dari luar kampus, gunakan sambungan VPN resmi UNTAR.
- **Akun Resmi Terdaftar:** Anda memiliki akun resmi pegawai LINTAR yang sudah didaftarkan ke dalam sistem backup oleh penanggung jawab PUSDATIN.

---

# BAB 3. PANDUAN LENGKAP PENGGUNAAN SISTEM

Bab ini memandu Anda dalam menggunakan seluruh menu pada sistem backup dan pemulihan data LINTAR. Agar alur kerja mudah diikuti sesuai peran di PUSDATIN, penjelasan dibagi menjadi tiga subbab utama: langkah masuk dan navigasi bersama, panduan khusus untuk pimpinan/pengawas (Manager), serta panduan khusus untuk staf pelaksana harian (Staf Operasional).

## 3.1 Panduan Masuk dan Mengenal Menu (Untuk Semua Pengguna)
Bagian ini menjelaskan cara masuk ke dalam aplikasi dan mengenali menu-menu utama di layar. Langkah ini berlaku bagi siapa saja yang memiliki akun di sistem.

### 3.1.1 Langkah-Langkah Masuk (Login) ke Sistem
Ikuti langkah mudah berikut untuk masuk ke portal aplikasi:
1. **Buka Browser:** Buka Google Chrome atau Microsoft Edge pada komputer Anda, lalu ketik alamat tautan website aplikasi LINTAR yang diberikan oleh administrator PUSDATIN.
2. **Ketikkan NIK dan Kata Sandi:** Masukkan Nomor Induk Karyawan (NIK) resmi Anda dan kata sandi akun LINTAR pada kolom yang tersedia.
3. **Klik Tombol Masuk:** Klik tombol Login berwarna merah. Jika data akun sesuai, Anda akan langsung diarahkan ke halaman utama modul pencadangan data.

> **Gambar 3.1** Halaman Masuk (Login) Sistem LINTAR

### 3.1.2 Mengenal Menu dan Tampilan Atas Layar
Setelah berhasil masuk, perhatikan bagian atas layar Anda (*Header Bar*):
- **Logo LINTAR & Judul Modul:** Menampilkan logo universitas dan nama sistem yang menandakan modul backup data sedang aktif.
- **Kelompok Menu Operasional:** Berisi menu tindakan data, yaitu Pencadangan Data, Pemulihan Data, dan Ekspor Database. Menu ini digunakan oleh Staf Operasional untuk menjalankan pekerjaan pemindahan data.
- **Kelompok Menu Pemantauan:** Berisi menu pengawasan, yaitu Dashboard, Riwayat Proses, Laporan, dan Kelola Pengguna. Menu ini dapat dibuka oleh pimpinan (Manager) maupun staf.
- **Informasi Pengguna Masuk:** Menampilkan NIK pegawai dan status peran Anda di pojok kanan atas layar.

> **Gambar 3.2** Tata Letak Menu Utama pada Bagian Atas Layar

---

## 3.2 Panduan Khusus untuk Peran Manager (Pimpinan & Pengawasan)
Peran Manager diperuntukkan bagi Kepala PUSDATIN, koordinator unit, maupun pimpinan yang membutuhkan wewenang untuk melihat perkembangan sistem, memeriksa kesehatan server, mengecek keselarasan data antar-database, serta mengunduh dokumen laporan resmi untuk pertanggungjawaban. Pada peran ini, tombol-tombol yang dapat mengubah atau menghapus data dinonaktifkan secara otomatis agar tidak terjadi kesalahan klik.

### 3.2.1 Membaca Layar Dashboard Pemantauan Kondisi Sistem
Layar Dashboard memberikan gambaran menyeluruh tentang kondisi kesehatan server dan data cadangan dalam satu halaman ringkas. Untuk membukanya, klik menu **Pemantauan > Dashboard** pada bilah menu atas.

Berikut panduan membaca informasi penting pada dashboard:
- **Status Server Cadangan (Agen):** Lampu indikator di kiri atas menunjukkan status server cadangan. Jika berwarna Hijau bertuliskan **READY**, artinya server cadangan menyala normal, jaringan stabil, dan sistem siap memproses data. Jika berwarna Merah bertuliskan **OFFLINE**, artinya komputer server cadangan sedang padam atau kabel jaringannya terlepas.
- **Kapasitas Data Fisik:** Menampilkan perbandingan total data perkuliahan antara sistem utama yang aktif dengan server cadangan. Angka jumlah baris disajikan dalam format ringkas yang mudah dibaca (misalnya: **11.7jt baris**) dengan teks berwarna hitam tegas (`#0f172a`), sehingga pimpinan dapat langsung memahami skala data tanpa harus menghitung deretan digit angka yang panjang.
- **Persentase Data Aktif yang Sudah Terbackup:** Menampilkan grafik lingkaran/persentase yang menggambarkan seberapa banyak data aktif yang telah berhasil disalin ke server cadangan. Ini memudahkan pimpinan memastikan tidak ada riwayat akademik mahasiswa yang tertinggal.
- **Status Keselarasan Data & Rincian:** Menampilkan status apakah data mahasiswa pada tiap semester sudah sama persis antara database utama dan cadangan. Label Hijau (**VERIFIED**) artinya data 100% cocok, Abu-abu (**ARCHIVED**) artinya data sudah tersimpan lengkap di cadangan, dan Merah (**MISMATCH**) artinya ada selisih data. Anda dapat mengklik kotak ini untuk membuka jendela *pop-up* rincian data yang bersih dan mudah dipahami tanpa menampilkan istilah teknis sistem yang membingungkan.

> **Gambar 3.3** Tampilan Layar Dashboard Pemantauan

### 3.2.2 Memantau Antrean Proses dan Melihat Catatan Riwayat
Manager dapat melihat pekerjaan apa saja yang sedang berlangsung maupun yang sudah selesai melalui menu **Pemantauan > Riwayat Proses**. Halaman ini memiliki dua tab pilihan:
1. **Melihat Antrean yang Sedang Berjalan:**
   Klik tab **Antrean Berjalan**. Jika sedang ada proses backup atau penarikan data yang dijalankan staf, Anda dapat melihat garis persentase kemajuan data bergerak secara langsung (*live progress bar*), nama tabel yang sedang disalin, serta jumlah baris data yang berhasil dipindahkan setiap detiknya.

   > **Gambar 3.4** Tampilan Antrean Proses yang Sedang Berjalan (Progress Bar)

2. **Melihat Riwayat Proses yang Selesai:**
   Klik tab **Riwayat Proses Selesai**. Anda dapat memeriksa catatan lengkap seluruh pekerjaan yang pernah dijalankan. Tersedia kotak penyaring (*filter*) untuk melihat riwayat berdasarkan Jenis Pekerjaan (Backup, Pemulihan, Ekspor) maupun Status (Berhasil atau Gagal). Tabel menampilkan waktu pembuatan, jenis pekerjaan, status selesai, serta durasi pengerjaan.

   > **Gambar 3.5** Daftar Riwayat Proses yang Telah Selesai

### 3.2.3 Melihat Ringkasan Kinerja dan Mengunduh Laporan Resmi (PDF)
Modul Laporan digunakan untuk membuat rekapitulasi data resmi yang siap dilaporkan kepada pimpinan universitas. Cara membuat dan mengunduh laporannya adalah sebagai berikut:
1. **Buka Menu Laporan:** Klik menu **Pemantauan > Laporan** pada bilah menu navigasi atas.
2. **Tentukan Periode Tanggal:** Pilih **Tanggal Awal** dan **Tanggal Akhir** laporan yang diinginkan, kemudian klik tombol merah **Tampilkan Laporan**.
3. **Periksa Ringkasan Angka:** Sistem akan menampilkan 4 kotak ringkasan utama: **Total Proses** (banyaknya pekerjaan), **Berhasil** (pekerjaan yang sukses), **Gagal / Dibatalkan** (pekerjaan yang bermasalah), serta **Rata-rata Durasi** (waktu rata-rata yang dibutuhkan).
4. **Unduh Berkas PDF Resmi:** Klik tombol merah bertuliskan **Ekspor PDF** di kanan atas. Sistem akan langsung mengunduh berkas laporan resmi lengkap dengan kop universitas Tarumanagara, tabel ringkasan, dan rincian pekerjaan yang rapi dan siap dicetak.

> **Gambar 3.6** Halaman Pengaturan Periode dan Tampilan Ringkasan Laporan  
> **Gambar 3.7** Contoh Berkas Laporan Resmi (PDF) Hasil Unduhan

---

## 3.3 Panduan Khusus untuk Peran Staf Operasional (Pelaksana Tugas)
Peran Staf Operasional memiliki kewenangan penuh untuk melaksanakan pekerjaan teknis sehari-hari. Tugas staf meliputi menjalankan backup data per semester, menyetel jadwal backup otomatis, memulihkan data mahasiswa yang diminta pihak fakultas, menyelaraskan data jika ada perbedaan, membuat berkas cadangan fisik `.bak`, serta membatalkan antrean jika terjadi kekeliruan.

### 3.3.1 Menjalankan Backup Manual per Semester (Tahun Akademik)
Fitur ini digunakan saat staf ingin mencadangkan data mahasiswa pada semester tertentu secara langsung:
1. **Buka Menu Backup Data:** Klik menu **Operasional > Backup Data** pada menu atas, lalu pilih tab **Backup Tahun Akademik**.
2. **Pilih Semester yang Ingin Dibackup:** Pilih kode Tahun Akademik pada kotak pilihan *drop-down* (misalnya: `19932` untuk semester genap tahun 1993).
3. **Tentukan Tabel yang Disalin:** Beri centang pada data yang ingin dicadangkan. Kotak Biodata Mahasiswa terkunci otomatis demi menjaga data induk tetap aman, lalu centang Registrasi, KRS, dan Absensi sesuai kebutuhan.
4. **Pilih Cara Penyalinan:** Pilih salah satu dari tiga pilihan:
   - *Hanya yang Belum Ada di Cadangan* (pilihan terbaik dan paling cepat karena melewati data yang sudah pernah dicadangkan).
   - *Semua Baris* (menyalin ulang seluruhnya).
   - *Perbarui Perubahan* (memperbarui data jika ada perubahan terbaru).
5. **Jalankan Pencadangan:** Klik tombol merah **Backup Sekarang** di kanan bawah, lalu klik tombol **Ya, Jalankan Backup** pada kotak konfirmasi. Sistem langsung membuat tiket antrean dan menampilkan garis kemajuan proses di layar.

> **Gambar 3.8** Formulir Menjalankan Backup Manual per Semester

### 3.3.2 Mengatur Jadwal Backup Otomatis
Fitur backup otomatis berguna agar sistem menyalin data mahasiswa lama secara mandiri setiap malam tanpa perlu dijalankan manual oleh staf setiap hari. Langkah pengaturannya:
1. **Buka Tab Backup Otomatis:** Klik menu **Operasional > Backup Data**, lalu pilih tab **Backup Otomatis**.
2. **Nyalakan Penjadwalan:** Geser tombol saklar Status Penjadwalan ke posisi **Aktif (ON)**.
3. **Atur Jam Eksekusi:** Pilih frekuensi harian (disarankan memilih **pukul 02:00 WIB** dini hari saat aktivitas jaringan kampus sedang sepi).
4. **Tentukan Batasan Semester:** Tentukan batas semester acuan (misalnya cadangkan otomatis seluruh semester sebelum tahun tertentu) dan pastikan tabel akademik yang ingin disertakan sudah tercentang.
5. **Simpan Pengaturan:** Klik tombol hijau **Simpan Pengaturan**. Mulai saat itu, sistem akan bekerja otomatis mencadangkan data setiap malam sesuai jadwal yang Anda tentukan.

> **Gambar 3.9** Layar Pengaturan Jadwal Backup Otomatis

### 3.3.3 Menyamakan Data (Rekonsiliasi) dan Menarik Data per Semester
Fitur ini digunakan untuk memastikan jumlah data mahasiswa antar-database benar-benar cocok, sekaligus dapat digunakan untuk memulihkan seluruh data satu semester sekaligus ke sistem utama LINTAR:
1. **Buka Tab Rekonsiliasi:** Klik menu **Pemantauan > Riwayat Proses**, lalu pilih tab **Rekonsiliasi per Periode**.
2. **Periksa Tabel Kesamaan Data:** Perhatikan kolom Tahun Akademik, Jumlah di Cadangan, Jumlah di Data Aktif, dan Status. Jika muncul label Hijau (**Sesuai**), berarti data sudah persis sama. Jika muncul label Merah (**Selisih**), berarti ada data yang belum masuk ke cadangan.
3. **Segarkan Status:** Klik tombol **Cek Verifikasi Sekarang** jika Anda ingin memastikan status kesamaan data terbaru.
4. **Sinkronkan atau Pulihkan Data:** Pada baris semester yang ingin Anda pulihkan kembali ke sistem utama, klik tombol **Sinkronkan Data**. Sistem akan menyalin data yang belum ada ke database utama secara aman tanpa menimpa data yang sedang berjalan.

> **Gambar 3.10** Halaman Pengecekan Keselarasan dan Pemulihan per Semester

### 3.3.4 Mencari dan Memulihkan Data Mahasiswa per NIM (Tarik Data Cepat)
Fitur *On-Demand Retrieval* ini adalah keunggulan utama sistem. Jika ada mahasiswa alumni atau angkatan lama yang membutuhkan data perkuliahan, staf PUSDATIN dapat mencarinya dan memulihkan seluruh riwayat kuliahnya ke sistem aktif hanya dalam hitungan detik:
1. **Buka Menu Pemulihan:** Klik menu **Operasional > Pemulihan Data**, lalu pilih tab **Pemulihan per NIM**.
2. **Ketikkan Kata Kunci:** Ketik Nomor Induk Mahasiswa (misal: `115140025`) atau Nama Mahasiswa (misal: `STEPHEN`) pada kotak pencarian, dan pilih filter tahun bila diperlukan.
3. **Klik Cari:** Klik tombol merah **Cari**. Sistem akan menampilkan data identitas mahasiswa yang cocok pada tabel di bawahnya.
4. **Klik Tombol Pulihkan:** Pada baris mahasiswa yang dituju, klik tombol hijau bertuliskan **Pulihkan**, kemudian klik tombol **Ya, Pulihkan** pada jendela konfirmasi.
5. **Selesai:** Dalam beberapa detik, data profil, KRS, pendaftaran semester, dan riwayat presensi mahasiswa tersebut akan disalin kembali ke sistem utama LINTAR secara aman tanpa menimpa data yang sudah ada.

> **Gambar 3.11** Layar Pencarian dan Pemulihan Data Mahasiswa per NIM

### 3.3.5 Membuat Berkas Cadangan Fisik (.bak)
Fitur ekspor digunakan untuk mengemas seluruh basis data cadangan menjadi satu berkas file fisik (`.bak`). Berkas ini aman dipindahkan ke harddisk eksternal atau media penyimpanan terpisah untuk arsip bertahun-tahun:
1. **Buka Menu Ekspor:** Klik menu **Operasional > Ekspor .BAK** pada menu atas.
2. **Periksa Ruang Penyimpanan:** Periksa kapasitas database dan folder tempat penyimpanan file di server.
3. **Mulai Ekspor:** Klik tombol merah **Buat File .BAK Sekarang**, lalu setujui kotak konfirmasi.
4. **Pengecekan Otomatis:** Setelah berkas selesai dibuat, sistem akan langsung mengecek keutuhan fisik file cadangan tersebut secara otomatis untuk memastikan file tidak rusak. Ukuran file (dalam MB) dan waktu pembuatan akan dicatat rapi pada tabel riwayat ekspor di bawahnya.

> **Gambar 3.12** Halaman Pembuatan Berkas Cadangan Fisik .bak

### 3.3.6 Membatalkan Proses yang Sedang Berjalan (Jika Salah Pilih)
Jika staf salah memilih semester saat memulai backup, atau server mendadak butuh diistirahatkan, staf dapat menghentikan pekerjaan dengan aman:
1. **Buka Antrean Berjalan:** Buka menu **Pemantauan > Riwayat Proses**, lalu pilih tab **Antrean Berjalan**.
2. **Klik Batalkan:** Pada kartu pekerjaan yang sedang berjalan, klik tombol merah **Batalkan Pekerjaan**.
3. **Konfirmasi:** Klik **Ya** pada kotak konfirmasi. Sistem segera menghentikan proses penyalinan dengan tertib tanpa merusak atau membuat data di sistem utama menjadi kacau.

---

# BAB 4. PENGELOLAAN PENGGUNA DAN HAK AKSES

## 4.1 Perbedaan Wewenang Antara Staf dan Manager
Aplikasi menerapkan pembatasan hak akses berbasis peran (*Role-Based Access Control*) yang ketat. Tujuannya adalah agar fungsi pemindahan data hanya dapat dieksekusi oleh staf yang berwenang, sementara pihak pimpinan memiliki hak penuh untuk memantau tanpa resiko mengubah data secara tidak sengaja. Rincian perbedaannya dapat dilihat pada tabel berikut:

**Tabel 4.1 Daftar Hak Akses Pengguna Berdasarkan Peran**

| Menu dan Fungsi di Dalam Aplikasi | Staf Operasional | Manager | Pengguna Lain (Tanpa Izin) |
| :--- | :---: | :---: | :---: |
| Membuka Dashboard & Memantau Kondisi Server | Bisa (Penuh) | Bisa (Penuh) | Tidak Bisa |
| Melihat Jumlah Data & Kesamaan Antar-Database | Bisa (Penuh) | Bisa (Penuh) | Tidak Bisa |
| Menjalankan Backup Manual per Semester | Bisa (Penuh) | Tidak Bisa (Terkunci) | Tidak Bisa |
| Mengatur Jadwal Backup Otomatis Setiap Malam | Bisa (Penuh) | Tidak Bisa (Terkunci) | Tidak Bisa |
| Memulihkan Data Mahasiswa (per NIM atau Semester) | Bisa (Penuh) | Tidak Bisa (Terkunci) | Tidak Bisa |
| Membuat Berkas Arsip Fisik (`.bak`) | Bisa (Penuh) | Tidak Bisa (Terkunci) | Tidak Bisa |
| Membatalkan Antrean Proses yang Sedang Berjalan | Bisa (Penuh) | Tidak Bisa (Terkunci) | Tidak Bisa |
| Melihat Log Riwayat Pekerjaan Sebelumnya | Bisa (Penuh) | Bisa (Penuh) | Tidak Bisa |
| Melihat Ringkasan & Mengunduh Laporan PDF | Bisa (Penuh) | Bisa (Penuh) | Tidak Bisa |
| Mengelola Pengguna (Tambah Akun & Ganti Peran) | Bisa (Penuh) | Hanya Bisa Melihat | Tidak Bisa |

## 4.2 Cara Menambahkan Pengguna Baru
Penambahan akun operator baru dilakukan oleh staf penanggung jawab melalui langkah mudah berikut:
1. **Buka Menu Pengguna:** Masuk menggunakan akun yang berwenang, lalu klik menu **Pemantauan > Pengguna** pada menu navigasi atas.
2. **Masukkan NIK Pegawai:** Pada formulir Daftarkan Pengguna, ketikkan NIK resmi pegawai yang ingin didaftarkan (misalnya: `20014001`).
3. **Pilih Peran Kerja:** Tentukan tingkat peran yang sesuai dengan tugasnya, apakah sebagai Staf Operasional atau Manager.
4. **Klik Daftarkan:** Klik tombol hijau **Daftarkan Pengguna**. Pengguna baru akan langsung tercatat di tabel dan bisa langsung digunakan untuk masuk ke modul sistem.

> **Gambar 4.1** Formulir Pendaftaran dan Pengaturan Pengguna

## 4.3 Cara Mengubah Peran dan Menonaktifkan Pengguna
Pengaturan akun yang sudah terdaftar dapat dilakukan langsung melalui tabel **Daftar Pengguna**:
- **Mengganti Peran:** Jika ada staf yang berpindah tugas, klik tombol abu-abu (Staf atau Manager) pada baris namanya untuk menyesuaikan hak aksesnya.
- **Menonaktifkan Akun:** Jika pegawai sudah tidak bertugas lagi di unit tersebut, klik tombol merah berikon tempat sampah. Akunnya akan langsung dinonaktifkan sehingga tidak bisa membuka modul ini lagi. Anda dapat mengaktifkannya kembali sewaktu-waktu dengan mengklik tombol hijau berikon putar.

## 4.4 Pengaman Otomatis Agar Sistem Tidak Terkunci
Aplikasi dilengkapi dengan dua fitur pengaman pintar untuk mencegah kesalahan yang tidak disengaja:
- **Pengaman Akun Sendiri:** Anda tidak bisa menonaktifkan akun yang sedang Anda pakai untuk login saat ini. Tombol hapus otomatis terkunci pada akun Anda sendiri agar Anda tidak terkunci keluar sistem.
- **Pengaman Staf Terakhir:** Jika di dalam sistem hanya tersisa satu orang Staf Operasional, staf tersebut tidak bisa menurunkan perannya sendiri menjadi Manager. Ini memastikan sistem selalu memiliki minimal satu staf yang berwenang menjalankan operasional harian.

---

# BAB 5. PANDUAN PENANGANAN MASALAH (TROUBLESHOOTING)

## 5.1 Tabel Masalah yang Sering Ditemui dan Solusi Praktis
Jika Anda menemukan pesan error atau kendala saat menggunakan aplikasi, jangan panik. Tabel berikut merangkum masalah yang paling umum terjadi beserta langkah mudah penyelesaiannya:

**Tabel 5.1 Panduan Penanganan Masalah Cepat**

| Masalah yang Muncul | Apa Penyebabnya? | Langkah Praktis Mengatasinya |
| :--- | :--- | :--- |
| **Lampu Agen Berwarna Merah (OFFLINE) di Dashboard** | 1. Komputer/laptop server cadangan belum dinyalakan.<br>2. Kabel LAN atau Wi-Fi kantor terlepas/terputus.<br>3. Program agen backup di server cadangan belum dijalankan. | Pastikan komputer server cadangan sudah menyala, kabel jaringan terpasang dengan baik, lalu jalankan program agen backup di server tersebut. Tunggu 1 menit hingga lampu kembali hijau (**READY**). |
| **Permintaan Ditolak (Peringatan: Masih ada proses lain yang berjalan)** | Masih ada pekerjaan backup atau pemulihan sebelumnya yang sedang berjalan di antrean, atau pekerjaan sebelumnya terhenti mendadak. | 1. Buka menu Riwayat Proses > Antrean Berjalan.<br>2. Jika proses sedang berjalan, tunggu beberapa menit sampai tuntas.<br>3. Jika macet karena kabel terputus, klik tombol merah Batalkan Pekerjaan untuk me-reset antrean. |
| **Status Semester Menunjukkan Selisih (Label Merah MISMATCH)** | Ada data mahasiswa baru atau perubahan di database utama yang belum sempat disalin ke server cadangan. | 1. Buka menu Riwayat Proses > Rekonsiliasi per Periode.<br>2. Cari semester yang berwarna merah tersebut.<br>3. Klik tombol Sinkronkan Data pada baris tersebut untuk menyalin data terbaru secara otomatis. |
| **Muncul Pesan: Data Induk Mahasiswa Belum Lengkap** | Ada data KRS atau kehadiran yang dicadangkan tanpa menyertakan Biodata Mahasiswanya. | Lakukan backup ulang untuk semester tersebut dan pastikan kotak Biodata Mahasiswa ikut tercentang agar riwayat mahasiswa utuh. |
| **Gagal Saat Membuat Berkas Ekspor .bak** | Sisa ruang penyimpanan pada harddisk server cadangan sudah hampir habis, atau kapasitas tidak mencukupi. | Periksa ruang harddisk pada server cadangan, hapus berkas lama yang sudah tidak terpakai, lalu klik kembali tombol Buat File .BAK Sekarang. |
| **Layar Tiba-Tiba Kembali ke Halaman Login** | Waktu sesi Anda telah berakhir otomatis demi keamanan karena tidak ada aktivitas klik selama lebih dari 20 menit (*Session Timeout*). | Cukup ketikkan kembali NIK dan kata sandi Anda pada layar login untuk melanjutkan pekerjaan. |

## 5.2 Langkah Penanganan Saat Listrik Padam atau Koneksi Terputus
Jika proses transfer data mendadak terhenti karena pemadaman listrik di kantor atau server cadangan mendadak mati, Anda tidak perlu khawatir data akan rusak. Cukup ikuti empat langkah sederhana ini:
1. **Nyalakan Kembali Server:** Nyalakan kembali komputer server cadangan dan pastikan kabel jaringan LAN atau koneksi Wi-Fi kampus sudah tersambung.
2. **Tunggu Lampu Hijau:** Tunggu sekitar 1 sampai 2 menit sampai lampu status agen pada dashboard web kembali menunjukkan warna hijau bertuliskan **READY**.
3. **Pembersihan Otomatis oleh Sistem:** Pekerjaan yang sempat terhenti lebih dari 10 menit akan otomatis ditandai Gagal oleh sistem agar tidak menggantung di antrean.
4. **Jalankan Ulang Tanpa Khawatir:** Staf dapat langsung mengklik tombol backup atau pemulihan ulang. Sistem dijamin tidak akan menduplikasi data, karena sistem hanya akan menyalin data yang belum sempat masuk sebelumnya.
