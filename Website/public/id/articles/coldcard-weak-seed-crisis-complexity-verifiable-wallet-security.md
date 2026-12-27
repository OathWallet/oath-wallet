# Apa yang terjadi pada Coldcard

Oath Research · September 3, 2026

https://oathwallet.org/id/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: imbauan keamanan Coldcard — versi terdampak, cakupan entropi, rilis perbaikan, dan panduan migrasi.

Menurut [imbauan resmi Coinkite](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/), firmware yang terdampak menggunakan jalur pembuatan seed yang cacat. Seed dompet yang dibuat pada firmware Mk2 atau Mk3 versi 4.0.1 hingga 4.1.9 berisiko, kecuali telah ditambahkan entropi dadu privat dan independen yang memadai atau passphrase BIP39 yang kuat dan unik menciptakan penghalang tambahan. Imbauan tersebut juga mencakup seed yang dihasilkan pada perangkat Mk4, Mk5, dan Q sebelum rilis Standard atau Edge yang telah diperbaiki. Untuk perangkat yang lebih baru itu, Coinkite melaporkan sekitar 72 bit entropi, bukan 128 bit sebagaimana dimaksud.

Kegagalan itu berasal dari firmware yang dirilis pada Maret 2021 dan tetap laten selama bertahun-tahun. Perlindungan perangkat keras bekerja pada rahasia yang diberikan kepadanya; masalahnya, proses pembuatan rahasia tidak menyediakan tingkat ketidakpastian yang diharapkan. Setelah penyerang dapat mengenumerasi seed yang masuk akal dengan biaya yang layak, blockchain publik menyediakan uji keanggotaan yang sempurna: turunkan alamat, cari yang menyimpan nilai, lalu tanda tangani dengan kunci mana pun yang berhasil dipulihkan. Tidak diperlukan prompt phishing, sesi USB, paket curian, maupun akses fisik.

Seed dompet tidak aman hanya karena tampak acak bagi manusia. Seed aman ketika tidak ada penyerang yang secara layak dapat membedakan atau mengenumerasi kemungkinan yang mendasarinya. Setiap bit entropi melipatgandakan ruang pencarian. Penurunan dari 128 bit menjadi 72 bit bukan membuat seed “sedikit lebih lemah”; penurunan itu menghilangkan 56 pelipatan beban kerja. Ruang pencarian efektif yang lebih kecil lagi mengubah pencarian yang mustahil secara astronomis menjadi sebuah proyek rekayasa.

Kata-kata pemulihan tetap valid secara sintaksis. Alamatnya tampak biasa. Perangkat keras menandatangani secara normal. Cadangan dapat dipulihkan dengan benar. Ini adalah kegagalan senyap: setiap ritual yang terlihat dapat berhasil ketika landasan keamanannya sebenarnya telah runtuh. Itulah tepatnya alasan pembuatan angka acak membutuhkan pengujian deterministik pada rangkaian penghubung, instrumentasi perangkat nyata pada sumber entropi, dan bukti rilis yang menghubungkan sumber yang telah ditinjau dengan firmware yang dikirimkan.

## Memperbarui firmware tidak memperbaiki seed lama

Firmware yang telah diperbaiki mengoreksi pembuatan seed pada masa mendatang; firmware tersebut tidak dapat menambahkan entropi secara retroaktif ke seed yang sudah ada. Dompet yang dipulihkan dari seed itu ke perangkat keras baru tetap dikendalikan oleh rahasia rentan yang sama. Mengganti selubung logam, memasang aplikasi seluler, atau memindahkan kata-katanya ke merek lain tidak mengubah kunci. Dana harus dipindahkan ke alamat yang diturunkan dari seed yang baru dibuat dan dilindungi secara independen.

Berdasarkan verifikasi pada 3 September 2026, halaman status Coldcard mencantumkan Mk4/Mk5 Standard 5.6.1 dan Q Standard 1.5.1Q sebagai rilis Standard yang direkomendasikan. Versi minimum yang telah diperbaiki adalah Mk2/Mk3 4.2.0 atau lebih baru; Mk4/Mk5 Standard 5.6.0 atau lebih baru; Q Standard 1.5.0Q atau lebih baru; Mk4/Mk5 Edge 6.6.0X atau lebih baru; dan Q Edge 6.6.0QX atau lebih baru. Kanal rilis itu penting: versi Edge yang secara numerik lebih tinggi tidak otomatis setara dengan rilis Standard yang telah diperbaiki.

### Jika Anda mungkin terdampak

- 

Tentukan model, kanal rilis, firmware yang digunakan ketika seed dibuat, serta apakah pengecualian resmi untuk dadu independen jelas berlaku. Jika Anda ragu, anggap seed tersebut terdampak.

- 

Gunakan hanya petunjuk resmi. Buka imbauan Coldcard dan halaman status keamanannya secara langsung, verifikasi firmware yang ditandatangani dan hash yang dipublikasikan, serta tolak “bantuan migrasi” yang tidak diminta. Tidak ada pihak pemberi bantuan yang sah yang memerlukan frasa pemulihan Anda.

- 

Buat seed yang sepenuhnya baru di lingkungan yang telah diperbaiki. Jangan mengedit, mengacak ulang, atau menambahkan kata pada frasa lama. Dompet baru membutuhkan entropi baru. Untuk saldo yang signifikan, pertimbangkan implementasi independen atau kebijakan multisignature yang dirancang dengan tepat agar jalur seed dari satu vendor bukan satu-satunya akar kepercayaan.

- 

Verifikasi pemulihan sebelum mengirim dana. Catat cadangan secara privat, pulihkan dalam proses yang terkendali, dan konfirmasikan sidik jari publik atau alamat penerima yang diharapkan. Cadangan yang tidak pernah diuji hanyalah sebuah asumsi.

- 

Pindahkan sedikit dana sebagai pengujian, lalu sisanya. Verifikasi tujuan dan konfirmasi sebelum memindahkan seluruh saldo. Hindari improvisasi yang tergesa-gesa, tetapi jangan menyamakan prosedur yang tenang dengan izin untuk menunda penanganan seed yang telah terpapar.

- 

Pensiunkan seed lama. Pembaruan firmware dan passphrase kuat yang ditambahkan kemudian tidak memperbaikinya. Simpan catatan yang diperlukan untuk keperluan pajak atau hukum tanpa mempertahankan salinan rahasia yang tidak diperlukan.

Coinkite menyatakan bahwa setidaknya 50 lemparan dadu yang adil, independen, dan privat dalam alur kerja Add Dice Rolls yang terdampak menyumbangkan setidaknya 128 bit hanya dari dadu; 99 lemparan atau lebih menyumbangkan sekitar 256 bit. Kondisi tepatnya penting. Jika urutannya dicatat, diamati, bias, tidak independen, atau meragukan, jangan menciptakan rasa aman hanya dari jumlahnya. Passphrase BIP39 kuat yang telah ada sebelumnya mungkin menambah penghalang, tetapi Coinkite tetap menganjurkan migrasi dan tidak menyatakan bahwa passphrase memperbaiki seed.

## Cara Oath melindungi kunci Anda

Oath dibangun dengan arsitektur kustodi yang berbeda: aplikasi iPhone dan iPad dengan kode sumber tersedia, bukan penanda tangan perangkat keras khusus. [Repositori publiknya](https://github.com/OathWallet/oath-wallet) menyediakan akses ke klien seluler dan petunjuk build di bawah lisensi MIT. [Model keamanan yang dipublikasikan](https://oathwallet.org/data/security-model.json) menyatakan bahwa rahasia dompet disimpan melalui iOS Keychain dengan cakupan aplikasi dan perlindungan yang hanya berlaku pada perangkat ini, sedangkan basis data lokal menyimpan referensi opak, bukan frasa pemulihan atau kunci privat. Transaksi dibuat dan ditandatangani pada perangkat sebelum data bertanda tangan dikirim ke infrastruktur jaringan.

Dokumentasi Apple mengenai [keamanan platform](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) menjelaskan penandatanganan kode wajib, pengembang yang teridentifikasi, peninjauan App Store otomatis dan oleh manusia, sandboxing, serta penegakan tanda tangan saat runtime. Dokumentasi [Keychain](https://support.apple.com/guide/security/secb0694df1a/1/web/1) menjelaskan perlindungan per item dan keterlibatan Secure Enclave dalam penanganan kunci Keychain. Semua itu merupakan kontrol platform yang nyata. Namun, semua itu bukan klaim bahwa kunci privat blockchain Oath sendiri adalah kunci Secure Enclave, dan Oath tidak membuat klaim tersebut.

### Catatan rilis

[Halaman keamanan](https://oathwallet.org/security) Oath menjelaskan penyimpanan kunci dan menyediakan tautan ke catatan rilis.

Setiap tinjauan mencantumkan versi kode sumber, pemeriksaan yang dilakukan, dan hasilnya.

Bandingkan versi yang Anda gunakan dengan versi yang ditinjau.

Di Oath, Anda meninjau dan menandatangani transaksi di perangkat Anda.

Lanjutkan dengan panduan Oath tentang [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [passphrase BIP39](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [model keamanan swasimpan](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model), serta [kode sandi aplikasi dan kontrol privasi](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Sumber primer dan teknis

- 

[Coinkite: imbauan keamanan Coldcard](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — versi terdampak, cakupan entropi, rilis perbaikan, dan panduan migrasi.

- 

[Coldcard: status keamanan terkini](https://coldcard.com/security/status) — rilis terkini, cakupan validasi independen, batasan, dan status laporan pascainsiden.

- 

[Keamanan Platform Apple: keamanan aplikasi dan penandatanganan kode](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — distribusi iOS, sandboxing, dan kontrol integritas runtime.
