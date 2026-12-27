# Coldcard’a ne oldu?

Oath Research · September 3, 2026

https://oathwallet.org/tr/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: Coldcard güvenlik duyurusu — etkilenen sürümler, entropi kapsamı, düzeltilmiş sürümler ve taşıma rehberi.

Coinkite’ın [resmî duyurusu](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/), etkilenen ürün yazılımının hatalı bir tohum oluşturma yolu kullandığını belirtiyor. Mk2 veya Mk3 cihazlarında 4.0.1 ile 4.1.9 arasındaki ürün yazılımı sürümleriyle oluşturulan cüzdan tohumları; yeterli miktarda özel ve bağımsız zar entropisi eklenmediği ya da güçlü ve benzersiz bir BIP39 parola ifadesi ek bir engel oluşturmadığı sürece risk altındaydı. Duyuru, düzeltilmiş standart veya Edge sürümlerinden önce Mk4, Mk5 ve Q cihazlarında oluşturulan tohumları da kapsıyor. Coinkite, bu sonraki cihazlarda amaçlanan 128 bit yerine yaklaşık 72 bit entropi bulunduğunu bildirdi.

Sorun, Mart 2021’de yayımlanan ürün yazılımında ortaya çıktı ve yıllarca gizli kaldı. Donanım koruması, kendisine verilen sır üzerinde çalışıyordu; sorun, sır oluşturma sürecinin beklenen belirsizliği sağlamamasıydı. Saldırgan makul maliyetle olası tohumları sıralayabildiği anda, herkese açık blok zinciri kusursuz bir üyelik testi sundu: adresleri türet, değer olup olmadığına bak ve ele geçirilen herhangi bir anahtarla imzala. Kimlik avı istemi, USB oturumu, çalınmış paket veya fiziksel erişim gerekmiyordu.

Bir cüzdan tohumu insana rastgele göründüğü için güvenli değildir. Altta yatan olasılıklar hiçbir saldırgan tarafından uygulanabilir koşullarda ayırt edilemediğinde veya sıralanamadığında güvenlidir. Entropinin her biti arama uzayını iki katına çıkarır. 128 bitten 72 bite düşmek tohumu “biraz daha zayıf” kılmaz; yapılması gereken işi 56 kez ikiye katlama düzeyinde azaltır. Daha da küçük bir etkin arama uzayı, astronomik ölçüde olanaksız bir aramayı bir mühendislik projesine dönüştürür.

Kurtarma sözcükleri sözdizimsel olarak geçerliliğini korur. Adresler olağan görünür. Donanım normal biçimde imzalar. Yedekler doğru biçimde geri yüklenir. Bu sessiz bir arızadır: güvenliğin temel varsayımı çoktan çökmüşken görünür ritüellerin tümü başarıyla tamamlanabilir. Rastgele sayı üretecinin bağlantılarının belirlenimci testlerle sınanmasına, entropi kaynağının gerçek cihazlarda ölçümlenmesine ve incelenen kaynak kodu sevk edilen ürün yazılımına bağlayan sürüm kanıtlarına ihtiyaç duyulmasının nedeni tam da budur.

## Ürün yazılımını güncellemek eski bir tohumu onarmaz

Düzeltilmiş ürün yazılımı gelecekteki tohum üretimini düzeltir; zaten var olan bir tohuma geriye dönük olarak entropi ekleyemez. O tohumdan yeni donanıma geri yüklenen bir cüzdan, aynı savunmasız sırrın denetiminde kalır. Metal muhafazayı değiştirmek, bir mobil uygulama kurmak veya sözcükleri başka bir markaya taşımak anahtarı değiştirmez. Fonlar, yeni oluşturulmuş ve bağımsız biçimde korunan bir tohumdan türetilen adreslere taşınmalıdır.

3 Eylül 2026’da doğrulandığı üzere Coldcard’ın durum sayfası, Mk4/Mk5 standart 5.6.1 ve Q standart 1.5.1Q sürümlerini önerilen standart sürümler olarak listeliyordu. Düzeltilmiş en düşük sürümler Mk2/Mk3 için 4.2.0 veya sonrası; Mk4/Mk5 standart için 5.6.0 veya sonrası; Q standart için 1.5.0Q veya sonrası; Mk4/Mk5 Edge için 6.6.0X veya sonrası ve Q Edge için 6.6.0QX veya sonrasıydı. Sürüm kanalları önemlidir: Sayısal olarak daha yüksek bir Edge sürümü, düzeltilmiş bir standart sürüme kendiliğinden eşdeğer değildir.

### Etkilenmiş olabileceğinizi düşünüyorsanız

- 

Modeli, sürüm kanalını, tohum oluşturulurken kullanılan ürün yazılımını ve resmî bağımsız zar istisnasının açıkça geçerli olup olmadığını belirleyin. Emin değilseniz tohumu etkilenmiş kabul edin.

- 

Yalnızca resmî talimatları kullanın. Coldcard duyurusunu ve güvenlik durumu sayfasını doğrudan açın, imzalı ürün yazılımını ve yayımlanmış karma değerlerini doğrulayın, talep etmediğiniz “taşıma yardımı” tekliflerini reddedin. Meşru hiçbir yardımcı kurtarma ifadenize ihtiyaç duymaz.

- 

Hatanın giderildiği bir ortamda tümüyle yeni bir tohum oluşturun. Eski ifadedeki sözcükleri düzenlemeyin, karıştırmayın veya ifadeye sözcük eklemeyin. Yeni bir cüzdan yeni entropi gerektirir. Önemli bir bakiye söz konusuysa tek güven kökü bir sağlayıcının tohum üretim yolu olmasın diye bağımsız bir uygulamayı veya doğru tasarlanmış çoklu imza politikasını değerlendirin.

- 

Cüzdana fon aktarmadan önce kurtarmayı doğrulayın. Yedeği gizli biçimde kaydedin, denetimli bir süreçte geri yükleyin ve beklenen herkese açık parmak izini veya alım adresini doğrulayın. Hiç sınanmamış bir yedek yalnızca bir varsayımdır.

- 

Önce küçük bir deneme tutarı, ardından kalanı taşıyın. Bakiyenin tamamını taşımadan önce hedef adresi ve işlem onayını doğrulayın. Telaşlı doğaçlamalardan kaçının; ancak sakin bir prosedürü, açığa çıkmış bir tohumu erteleme izniyle karıştırmayın.

- 

Eski tohumu kullanımdan kaldırın. Ürün yazılımı güncellemesi ve sonradan eklenen güçlü bir parola ifadesi onu onarmaz. Sırrın gereksiz kopyalarını tutmadan vergi veya hukuk amacıyla gereken kayıtları saklayın.

Coinkite, etkilenen Add Dice Rolls iş akışında en az 50 adil, bağımsız ve gizli zar atışının yalnızca zarlardan en az 128 bit; 99 veya daha fazla atışın ise yaklaşık 256 bit katkı sağladığını belirtiyor. Kesin koşullar önemlidir. Dizi kaydedildiyse, gözlemlendiyse, yanlıysa, bağımsız değilse veya belirsizse sırf sayıdan güvenlik sonucu çıkarmayın. Önceden var olan güçlü bir BIP39 parola ifadesi ek bir engel oluşturabilir; ancak Coinkite yine de taşımayı öneriyor ve parola ifadesinin tohumu onardığını söylemiyor.

## Oath anahtarlarınızı nasıl korur?

Oath, özel bir donanım imzalayıcı yerine kaynak kodu erişilebilir bir iPhone ve iPad uygulamasına dayanan farklı bir saklama mimarisi üzerine kuruludur. [Herkese açık depo](https://github.com/OathWallet/oath-wallet), mobil istemciyi ve derleme talimatlarını MIT lisansı altında sunar. [Yayımlanmış güvenlik modeli](https://oathwallet.org/data/security-model.json), cüzdan sırlarının yalnızca bu cihaza özgü korumayla uygulama kapsamındaki iOS Anahtar Zinciri üzerinden saklandığını; yerel veritabanının ise kurtarma ifadeleri veya özel anahtarlar yerine opak referanslar tuttuğunu belirtir. İşlemler, imzalanmış veriler ağ altyapısına gönderilmeden önce cihaz üzerinde oluşturulur ve imzalanır.

Apple’ın [platform güvenliği belgeleri](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web), zorunlu kod imzalamayı, kimliği belirlenmiş geliştiricileri, otomatik ve insan eliyle App Store incelemesini, sanal alan kullanımını ve çalışma zamanında imza denetimini açıklar. [Anahtar Zinciri belgeleri](https://support.apple.com/guide/security/secb0694df1a/1/web/1) ise öğe bazında korumayı ve Anahtar Zinciri anahtarlarının işlenmesinde Secure Enclave’in rolünü açıklar. Bunlar gerçek platform denetimleridir. Oath’ın blok zinciri özel anahtarlarının kendilerinin Secure Enclave anahtarları olduğu iddiası değildir; Oath da böyle bir iddiada bulunmaz.

### Sürüm kayıtları

Oath [güvenlik sayfası](https://oathwallet.org/security) anahtarların nasıl saklandığını açıklar ve sürüm kayıtlarına bağlantı verir.

Her incelemede kaynak kodun sürümü, yapılan kontroller ve sonuçları yer alır.

Kullandığınız sürümle incelenen sürümü karşılaştırın.

Oath’ta işlemleri kendi cihazınızda inceleyip imzalarsınız.

Oath’ın şu konulardaki kılavuzlarıyla devam edin: [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [BIP39 parola ifadeleri](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [öz saklama güvenlik modeli](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model) ve [uygulama parolası ile gizlilik denetimleri](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Birincil ve teknik kaynaklar

- 

[Coinkite: Coldcard güvenlik duyurusu](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — etkilenen sürümler, entropi kapsamı, düzeltilmiş sürümler ve taşıma rehberi.

- 

[Coldcard: güncel güvenlik durumu](https://coldcard.com/security/status) — güncel sürümler, bağımsız doğrulamanın kapsamı, sınırlamalar ve olay sonrası incelemenin durumu.

- 

[Apple Platform Güvenliği: uygulama güvenliği ve kod imzalama](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — iOS dağıtımı, sanal alan kullanımı ve çalışma zamanı bütünlüğü denetimleri.
