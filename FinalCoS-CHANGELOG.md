# FinalCoS — perbaikan & maksimalisasi

Dari 8.223 → 8.858 baris. Sintaks terverifikasi `luau-compile`, lint `luau-analyze`
bersih dari global tak terdefinisi (sisa hanya API Roblox/executor).
Belum dites in-game; kalau ada error, kirim log console-nya.

## Bug kritis yang diperbaiki
- `ownModel()` dipanggil tapi tidak pernah didefinisikan → toggle Status pasti error. Sekarang didefinisikan, dan `getRoot()` memakai `workspace.Characters` + PrimaryPart sesuai CharacterController game.
- Rate-limit hook: `__index` function di banyak executor bisa mematikan script; sekarang dicek tipenya + pcall. Hook tidak menumpuk saat re-execute (state bersama di genv). Limit damage/ability dihapus karena hook global bisa menelan hit sah game; `StaminaIncrement` (server→client) dihapus dari daftar. Stamp InvokeServer ditulis sebelum wait (anti burst).
- `AC.disable()` dulu membunuh semua koneksi hub; sekarang hanya koneksi AC. `AC.enable()` idempoten. Listener prompt yang di-mute sekarang di-restore saat disable/unload.
- Unload sekarang benar-benar melepas semuanya: hook hitbox, wrapper GetWithModifiers, method aerial, cooldown ability, NoFog, Potato, quality level, FPS cap, state fitur. Tiap langkah di-pcall. Placeholder unload terdaftar sejak awal file.
- NoFog menyimpan dan me-restore semua properti (fog, atmosphere, color correction, air terrain, ocean/lake), koneksinya terdaftar.
- Potato: sweep async tidak lagi meng-apply setelah toggle off (token generasi), sub-toggle off me-restore kategorinya, quality/water di-restore, tabel saved weak-key, DescendantAdded diantre batch, crowd sweep cache per model.
- Farm tidak lagi teleport berulang ke target yang sama tiap 0,5 detik (kunci target + timeout). Shoom ditandai selesai hanya setelah server menjawab sukses (gagal = cooldown 10 detik, bukan blacklist 600). Candy cane tidak di-fire spam (blacklist 20 detik, dihitung sekali). Auto Currency tidak memblokir loop lain. Sweep region 12 detik sekali, bukan tiap tick.
- `visiting` eat/drink/mud tidak bisa macet selamanya (pcall + reset selalu), fire sekali bukan dua kali, rotasi prioritas eat/drink/mud, skip saat Food/Water penuh (kecuali mode Satiated), modul Sonar di-cache.
- Claim: daily/advent sekali per sesi, misi diantre satu-satu + diingat, cek tipe Value, tambah ClaimPendingReferralRewardsRemote.
- Tween lama tidak membunuh penerbangan baru; deadline mengikuti TweenSpeed; lift stall dibatasi.
- `smoothTp` aman dari karakter destroy, pertahankan rotasi, nolkan velocity.
- Aggro delayed report bisa dibatalkan (token), release memulihkan karakter yang dikunci.
- `readHpPct` mengembalikan HP aktual, bukan MaxHealth.
- Keen Observer: hanya attach dalam jarak, lepas saat menjauh/off, guard asset nil, remove dari registry WorldspaceGui.
- Laydown backoff saat server menolak, reset state lokal saat off.
- Status: tidak lagi fire StateAilment (ditolak server + tercatat), attribute dipasang ulang setelah respawn, peta modifier di-precompute (hot path GetWithModifiers jauh lebih ringan).
- Speed hook divalidasi dan bisa di-restore; hanya dipasang saat ada fitur yang butuh.
- Aerial/ability cooldown menyimpan nilai asli dan me-restore saat off/unload.
- Breath resume di 35% capacity, Stop di-pcall.
- Kill Aura: radius maks 200 (bukan 100.000), NPC dikecualikan, target PrimaryPart sesuai EntityRoot game, interval mengikuti BiteCooldown asli.
- Hitbox slider maks 25 (bukan 1000), API divalidasi, visual mengikuti part yang baru dibuat.
- Sonar/module loading retry 60 detik, per modul.
- ESP shoom pooling GUI (tidak destroy/recreate 200 BillboardGui tiap 1,5 detik), urut terdekat dulu, label satuan stud.
- `getRemote` cache + WaitForChild folder, `fire` warn sekali per remote.
- SpeedGuard throttle 0,15 detik dan cap terhadap SprintSpeed, bukan Speed jalan.
- Sheltered reassert 5 detik, bukan spam 1 detik.
- PurgeGui dimatikan default (prompt AC memakai PromptGui generik; purge nama tidak pernah match dan berisiko).

## Fitur baru
- Anti AFK (toggle di tab Misc).
- Claim referral reward ikut di Claim All.
- ESP/farm memakai cache scan shoom 1 detik.

## Yang sengaja tidak diubah
- UI library (panel ulqi VD) dan susunan tab.
- Semantik stack status (multiplier^stack memang maksud slidernya; OnGet game mengabaikan argumen stack, terverifikasi dari AilmentData dump).
- Argumen candy cane/currency/lake/mud yang belum terverifikasi dari dump tetap seperti semula.

## Fitur baru dari peta remote (section 12b)
- Aksi Creature (tab Main): Auto Hide Scent, Auto Call + tipe 1-4, Breath ON/OFF, Sit.
- Spawn Slot (tab Teleport): tombol Spawn Slot1-6, Despawn, Store creature aktif.
- Ekonomi & Token (tab Farm): Convert Shooms (slider jumlah), pakai token via BulkUseTokenRemote untuk 14 token utama (slider jumlah).
- Auto Token Spawn pickup: dengarkan SpawnTokenRemote dari server, teleport ke posisi token, ambil dengan GetSpawnedTokenRemote.
- Auto Complete Mission: coba CompleteMissionRemote semua misi tiap 45 detik lalu claim.
- Winter Event: tombol claim hadiah pohon Natal dan ambil snowballs.
- ESP tambahan (tab ESP): Food, Water, Candy Cane, Currency, semua pooling.
- Semua toggle baru ikut direset saat unload.

## Panel diganti KochiUI (Steal & Defend)
- Panel VD embedded (~6.000 baris) dibuang; sekarang memakai KochiUI
  yang sama dengan Ulqi SAD Slim, dimuat dari GitHub kochidevv.
- Logo Ulqi, ukuran window 760x500, HUD snap ke ujung layar,
  drag khusus jari pertama, konfirmasi Yes/No sebelum close.
- Adapter menjaga API lama, jadi seluruh kode fitur tidak berubah.
- Kalau KochiUI gagal load, fitur tetap jalan tanpa panel.
- File menyusut dari 9.208 menjadi ~3.850 baris.

## Perbaikan fitur mati (audit lawan dump)
- Snowballs: cari snow pile terdekat via tag Winter2026SnowPile,
  teleport, kirim folder.Name seperti jalur asli game.
- Auto Complete Mission dikunci toggle izin token terpisah;
  tanpa izin, FullMissionUnlockToken tidak disentuh.
- Token memakai UseTokenRemote(nama, slotAktif) per token,
  bukan BulkUseTokenRemote.
- Breath ON/OFF memanggil objek Breath karakter (Fire/Stop),
  bukan cuma BreathToggle.
- SpeedGuard/strict membaca attribute terkompresi "s"/"ss".
- Ikon tab hanya yang terbukti ada di KochiUI.
- Status SonicWings/HideInfo/HideScent dibuang (tanpa efek).
- Kill Aura radius maks 40; Ability no-cooldown dilabeli client.
- Tombol tempat bisa di-refresh setelah streaming wilayah baru.

## Ekonomi/token dihapus, Lay bebas gerak
- Section Ekonomi & Token (convert shooms + tombol pakai token)
  dihapus seluruhnya.
- Unlimited Laydown gaya Aggro: Laying tetap false (bebas
  bergerak, tanpa animasi), _updateSitLayData dinetralkan di
  karakter, server tetap dikirimi Lay(true) + Resting dan
  di-reassert tiap 3 detik.
- Laydown: aktivasi otomatis menunggu karakter diam dulu
  (kecepatan < 5), re-assert hanya saat diam lagi.
- Laydown: aktivasi sambil bergerak via rem sesaat otomatis
  (kecepatan disimpan, dinolkan 0,25-1 detik, Lay dikirim,
  kecepatan dikembalikan). Tidak perlu diam manual.

## Slider+input, close cepat, Potato lite
- Setiap slider sekarang punya input angka di bawahnya, sinkron
  dua arah, di-clamp ke min-max slider.
- Area sentuh tombol X diperbesar 48px; unload menghancurkan
  panel duluan sebelum restore berat.
- Potato ditulis ulang: tidak lagi ganti material semua part
  dunia (menghancurkan batching, penyebab FPS drop) dan tidak
  sweep seluruh dunia. Hanya FX, post effect, shadow creature
  lain, kualitas render 1, terrain decoration off.
  DescendantAdded disaring ClassName sebelum antre.
- Auto Eat/Drink/Mud: remote saja tanpa teleport kilat.
- Auto Eat/Drink/Mud dikembalikan ke teleport kilat
  (remote saja terbukti ditolak server).
- Eat/Drink burst 3x per kunjungan teleport, loop 0,8 detik.
- Tombol pintu HUD (Return) = Instant Lobby langsung,
  toggle "Tombol pintu = Instant Lobby" default nyala.

## Potato maksimal
- Lampu dunia, suara dunia, atmosphere/bintang, pantulan
  environment dimatikan.
- Streaming radius 450/300 (dunia jauh tidak dimuat).
- Creature pemain lain di atas jarak slider disembunyikan.
- Semua direstore saat Potato OFF.
- Potato CPU: throttle animasi creature lain, tabrakan lokal
  mereka mati, nameplate mati, FOV 60, streaming 300/200,
  Lighting Compatibility.
- FIX: CanCollide/CanTouch creature lain tidak lagi dimatikan
  (memutus deteksi gigitan, damage tidak masuk).
- FIX: sub-toggle Potato dimatikan sekarang benar-benar
  me-restore (refresh restore dulu baru terapkan ulang).
