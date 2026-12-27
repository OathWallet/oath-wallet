# Điều gì đã xảy ra với Coldcard

Oath Research · September 3, 2026

https://oathwallet.org/vi/articles/coldcard-weak-seed-crisis-complexity-verifiable-wallet-security

Coinkite: Khuyến cáo bảo mật Coldcard — các phiên bản bị ảnh hưởng, phạm vi entropy, bản phát hành sửa lỗi và hướng dẫn di chuyển.

Theo [khuyến cáo chính thức](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) của Coinkite, firmware bị ảnh hưởng đã sử dụng một luồng tạo seed có lỗi. Các seed ví được tạo trên firmware Mk2 hoặc Mk3 từ phiên bản 4.0.1 đến 4.1.9 có nguy cơ bị ảnh hưởng, trừ khi người dùng đã bổ sung đủ entropy từ xúc xắc theo cách riêng tư và độc lập, hoặc một passphrase BIP39 mạnh và duy nhất đã tạo thêm một rào cản. Khuyến cáo cũng bao gồm các seed được tạo trên thiết bị Mk4, Mk5 và Q trước những bản phát hành Standard hoặc Edge đã khắc phục lỗi. Với các thiết bị đời sau này, Coinkite báo cáo entropy vào khoảng 72 bit thay vì 128 bit như dự kiến.

Lỗi bắt nguồn từ firmware phát hành tháng 3 năm 2021 và âm thầm tồn tại trong nhiều năm. Cơ chế bảo vệ phần cứng vẫn hoạt động trên bí mật được cung cấp; vấn đề là quá trình tạo bí mật không tạo ra mức bất định như kỳ vọng. Khi kẻ tấn công có thể liệt kê các seed khả dĩ với chi phí khả thi, blockchain công khai trở thành một phép thử thuộc tập hoàn hảo: dẫn xuất địa chỉ, kiểm tra xem địa chỉ có tiền hay không và ký bằng bất kỳ khóa nào khôi phục được. Không cần lời nhắc lừa đảo, phiên USB, kiện hàng bị đánh cắp hay quyền truy cập vật lý.

Một seed ví không an toàn chỉ vì trông ngẫu nhiên đối với con người. Nó chỉ an toàn khi không đối thủ nào có thể phân biệt hoặc liệt kê các khả năng tiềm ẩn với chi phí khả thi. Mỗi bit entropy làm không gian tìm kiếm tăng gấp đôi. Giảm từ 128 bit xuống 72 bit không khiến seed chỉ “yếu hơn một chút”; nó loại bỏ 56 lần nhân đôi khối lượng công việc. Một không gian tìm kiếm hiệu dụng còn nhỏ hơn nữa có thể biến một phép tìm kiếm bất khả thi ở quy mô thiên văn thành một dự án kỹ thuật.

Các từ khôi phục vẫn hợp lệ về cú pháp. Các địa chỉ trông hoàn toàn bình thường. Phần cứng vẫn ký như thường lệ. Bản sao lưu vẫn khôi phục đúng. Đây là một thất bại âm thầm: mọi nghi thức hữu hình đều có thể thành công trong khi tiền đề bảo mật đã sụp đổ. Chính vì vậy, việc sinh số ngẫu nhiên cần có các kiểm thử tất định đối với cách kết nối, hoạt động đo kiểm nguồn entropy trên thiết bị thật và bằng chứng phát hành nối mã nguồn đã được rà soát với firmware được phân phối.

## Cập nhật firmware không sửa được một seed cũ

Firmware đã sửa lỗi sẽ khắc phục việc tạo seed trong tương lai; nó không thể bổ sung entropy hồi tố cho một seed đã tồn tại. Ví được khôi phục từ seed đó trên phần cứng mới vẫn nằm dưới quyền kiểm soát của chính bí mật dễ bị xâm phạm ấy. Thay lớp vỏ kim loại, cài ứng dụng di động hay chuyển các từ sang một thương hiệu khác đều không làm thay đổi khóa. Tiền phải được chuyển đến các địa chỉ dẫn xuất từ một seed mới được tạo và bảo vệ độc lập.

Theo kết quả xác minh ngày 3 tháng 9 năm 2026, trang trạng thái của Coldcard liệt kê Mk4/Mk5 Standard 5.6.1 và Q Standard 1.5.1Q là các bản phát hành Standard được khuyến nghị. Các phiên bản tối thiểu đã sửa lỗi là Mk2/Mk3 4.2.0 trở lên; Mk4/Mk5 Standard 5.6.0 trở lên; Q Standard 1.5.0Q trở lên; Mk4/Mk5 Edge 6.6.0X trở lên; và Q Edge 6.6.0QX trở lên. Kênh phát hành có ý nghĩa quan trọng: một phiên bản Edge có số hiệu cao hơn không đương nhiên tương đương với một bản phát hành Standard đã sửa lỗi.

### Nếu bạn có thể bị ảnh hưởng

- 

Hãy xác định mẫu thiết bị, kênh phát hành, firmware được dùng khi seed được tạo và liệu ngoại lệ chính thức dành cho xúc xắc độc lập có áp dụng rõ ràng hay không. Nếu không chắc chắn, hãy coi seed là bị ảnh hưởng.

- 

Chỉ làm theo hướng dẫn chính thức. Hãy truy cập trực tiếp khuyến cáo và trang trạng thái bảo mật của Coldcard, xác minh chữ ký firmware cùng các giá trị băm được công bố, đồng thời từ chối mọi lời “hỗ trợ di chuyển” không được yêu cầu. Không bên hỗ trợ hợp pháp nào cần cụm từ khôi phục của bạn.

- 

Tạo một seed hoàn toàn mới trong môi trường đã khắc phục lỗi. Không chỉnh sửa, xáo trộn hay nối thêm từ vào cụm từ cũ. Ví mới cần entropy mới. Với số dư đáng kể, hãy cân nhắc một bản triển khai độc lập hoặc chính sách đa chữ ký được thiết kế đúng cách để luồng tạo seed của một nhà cung cấp không phải là gốc tin cậy duy nhất.

- 

Xác minh khả năng khôi phục trước khi nạp tiền. Ghi lại bản sao lưu một cách riêng tư, khôi phục nó trong quy trình có kiểm soát và xác nhận dấu vân tay công khai hoặc địa chỉ nhận dự kiến. Một bản sao lưu chưa từng được kiểm thử chỉ là một giả định.

- 

Chuyển một khoản nhỏ để thử, rồi mới chuyển phần còn lại. Xác minh đích đến và xác nhận giao dịch trước khi chuyển toàn bộ số dư. Tránh ứng biến vội vàng, nhưng đừng nhầm một quy trình bình tĩnh với sự cho phép trì hoãn xử lý một seed đã bị phơi lộ.

- 

Ngừng sử dụng seed cũ. Cập nhật firmware và thêm một passphrase mạnh về sau đều không sửa được seed đó. Hãy lưu các hồ sơ cần thiết cho mục đích thuế hoặc pháp lý mà không giữ lại những bản sao bí mật không cần thiết.

Coinkite cho biết ít nhất 50 lần gieo xúc xắc công bằng, độc lập và riêng tư trong quy trình Add Dice Rolls bị ảnh hưởng đã đóng góp ít nhất 128 bit chỉ từ xúc xắc; từ 99 lần trở lên đóng góp khoảng 256 bit. Các điều kiện chính xác có ý nghĩa quyết định. Nếu chuỗi kết quả đã bị ghi lại, bị quan sát, có thiên lệch, không độc lập hoặc không chắc chắn, đừng suy diễn độ an toàn chỉ từ số lần gieo. Một passphrase BIP39 mạnh đã tồn tại từ trước có thể tạo thêm rào cản, nhưng Coinkite vẫn khuyên di chuyển và không mô tả passphrase như một cách sửa seed.

## Cách Oath bảo vệ khóa của bạn

Oath được xây dựng quanh một kiến trúc lưu ký khác: một ứng dụng iPhone và iPad có mã nguồn công khai để xem xét, thay vì một thiết bị ký phần cứng chuyên dụng. [Kho mã nguồn công khai](https://github.com/OathWallet/oath-wallet) công khai mã ứng dụng di động và hướng dẫn dựng theo giấy phép MIT. [Mô hình bảo mật đã công bố](https://oathwallet.org/data/security-model.json) nêu rằng bí mật của ví được lưu qua iOS Keychain trong phạm vi ứng dụng với chế độ bảo vệ chỉ dành cho thiết bị này, trong khi cơ sở dữ liệu cục bộ chỉ giữ các tham chiếu không tiết lộ nội dung thay vì cụm từ khôi phục hay khóa riêng. Giao dịch được tạo và ký trên thiết bị trước khi dữ liệu đã ký được gửi đến hạ tầng mạng.

Tài liệu của Apple về [bảo mật nền tảng](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) mô tả việc bắt buộc ký mã, nhà phát triển được định danh, quy trình xét duyệt App Store tự động và do con người thực hiện, cơ chế sandbox và thực thi chữ ký khi chạy. [Tài liệu về Keychain](https://support.apple.com/guide/security/secb0694df1a/1/web/1) mô tả cơ chế bảo vệ theo từng mục và sự tham gia của Secure Enclave vào việc xử lý khóa Keychain. Đây là những biện pháp kiểm soát nền tảng có thật. Chúng không phải là tuyên bố rằng bản thân các khóa riêng blockchain của Oath là khóa Secure Enclave, và Oath không đưa ra tuyên bố đó.

### Hồ sơ phát hành

[Trang bảo mật](https://oathwallet.org/security) của Oath giải thích cách lưu trữ khóa và liên kết đến hồ sơ phát hành.

Mỗi báo cáo ghi rõ phiên bản mã nguồn, các bước kiểm tra và kết quả.

Hãy so sánh phiên bản bạn dùng với phiên bản trong báo cáo.

Với Oath, bạn xem lại và ký giao dịch trên thiết bị của mình.

Hãy đọc tiếp các hướng dẫn của Oath về [Create your first wallet](https://help.oathwallet.org/articles/create-wallet), [passphrase BIP39](https://oathwallet.org/articles/add-bip39-passphrase-oath-wallet), [mô hình bảo mật tự lưu ký](https://oathwallet.org/articles/what-never-leaves-iphone-oath-self-custody-security-model) và [mã khóa ứng dụng cùng các biện pháp kiểm soát quyền riêng tư](https://oathwallet.org/articles/lock-oath-down-passcode-face-id-auto-lock-app-switcher-privacy).

## Nguồn chính và nguồn kỹ thuật

- 

[Coinkite: Khuyến cáo bảo mật Coldcard](https://blog.coinkite.com/coldcard-mk3-seed-generation-warning/) — các phiên bản bị ảnh hưởng, phạm vi entropy, bản phát hành sửa lỗi và hướng dẫn di chuyển.

- 

[Coldcard: Trạng thái bảo mật hiện tại](https://coldcard.com/security/status) — các bản phát hành hiện tại, phạm vi xác thực độc lập, giới hạn và tình trạng báo cáo hậu kiểm.

- 

[Apple Platform Security: Bảo mật ứng dụng và ký mã](https://support.apple.com/guide/security/intro-app-security-ios-ipados-visionos-secf49cad4db/web) — các biện pháp kiểm soát của iOS về phân phối, sandbox và tính toàn vẹn khi chạy.
