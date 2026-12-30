# Bài tập 5: Cơ chế Pull của Prometheus vs Push của đối thủ

* **Môn học:** [BE-105] DevOps
* **Session:** 13 - Giám sát hệ thống với Prometheus
* **Học viên:** sonledev

## Trả lời ngắn cho chuyên gia

- Prometheus không cần ai khai báo tay 1000 service. Nó hỏi **Service Discovery** (Kubernetes API, Consul, Eureka...) để lấy danh sách đang sống, rồi mới đi cào.
- Với Pull, server giám sát có chết thì Backend vẫn chạy như thường.
- Push vẫn cần trong một số trường hợp, rõ nhất là job chạy rồi tắt ngay. Prometheus có Pushgateway cho việc đó.

## 1. Hai mô hình khác nhau thế nào

```text
Pull:  Prometheus --- GET /metrics ---> Service      (Prometheus quyết định lúc nào lấy)
Push:  Service/Agent --- gửi số liệu ---> Server     (Service quyết định lúc nào gửi)
```

Push gồm DataDog, Telegraf, AWS CloudWatch. Thực tế các công cụ này thường có một agent đứng cạnh service: agent gom số liệu rồi mới gửi về trung tâm.

## 2. Vì sao Pull giúp Backend ít áp lực?

1. **Backend không phải lo đầu nhận.** Nó chỉ giữ các con số trong bộ nhớ và trả lời khi được hỏi. Với Push, nếu server nhận bị chậm hoặc chết, phía gửi phải lo timeout, gửi lại, xếp hàng chờ. Làm không khéo thì hàng chờ ăn hết RAM hoặc kéo chậm request của khách.
2. **Tải đều và biết trước.** Mỗi service bị hỏi 15 giây một lần, dù đang có 10 hay 10.000 request/giây. Bộ đếm chỉ cộng dồn, không gửi từng sự kiện.
3. **Server giám sát tự giữ nhịp.** 1000 service cùng bật lên không thể dội số liệu làm sập Prometheus. Quá tải thì tăng `scrape_interval` ở một chỗ, không phải sửa 1000 service.
4. **Biết ngay ai chết.** Cào không được thì `up = 0`. Với Push, im lặng có thể là chết, là mất mạng, hoặc chỉ là không có gì để gửi.

Nói cho công bằng: Push làm tốt (gửi nền, có agent, có giới hạn hàng chờ) thì cũng tránh được phần lớn vấn đề ở ý 1. Điểm hơn của Pull là service **không cần làm gì thêm** mà đã an toàn.

## 3. Auto-scaling: làm sao biết 1000 service mới ở đâu?

Nhờ **Service Discovery**. Service mới đằng nào cũng phải báo danh với hệ thống điều phối thì mới nhận được request. Prometheus dùng lại đúng danh sách đó.

```text
Pod mới bật --> Kubernetes API / Consul / Eureka biết --> Prometheus nhận danh sách mới --> cào
Pod tắt     --> bị gỡ khỏi danh sách                 --> Prometheus thôi cào
```

| Môi trường | Cấu hình | Cách biết service mới |
|---|---|---|
| Kubernetes | `kubernetes_sd_configs` | Theo dõi Kubernetes API, được báo khi Pod đổi |
| Consul | `consul_sd_configs` | Hỏi danh mục của Consul |
| Spring Cloud | `eureka_sd_configs` | Hỏi Eureka Server định kỳ |
| Docker Compose | `dns_sd_configs` | Hỏi DNS theo tên service |

Sau đó `relabel_configs` lọc xem ai cần cào và gắn nhãn (tên app, tên Pod). Mẫu cho cả ba loại đầu: [`demo/service-discovery-examples.yml`](demo/service-discovery-examples.yml).

**Đã thử thật:** một Prometheus dùng `dns_sd_configs`, không sửa cấu hình, không restart:

| Lệnh | Prometheus thấy |
|---|---|
| Bật 2 container | 2 target sau 9 giây |
| Tăng lên 6 | 6 target sau 11 giây |
| Giảm còn 1 | 1 target sau 3 giây |

## 4. Khi nào phải dùng Push (Pushgateway)?

Khi **job chạy một lần rồi tắt nhanh**: Cronjob, script backup, bước trong CI. Prometheus cào 15 giây một lần, còn job chỉ sống 3 giây thì gần như chắc chắn cào không kịp. Tệ hơn, số quan trọng nhất (xong chưa, xử lý bao nhiêu dòng) chỉ có ở giây cuối.

Cách làm: job đẩy kết quả vào Pushgateway trước khi tắt, Prometheus cào Pushgateway.

```bash
echo "backup_records 1234" | curl --data-binary @- http://pushgateway:9091/metrics/job/backup-dem
```

Pushgateway chỉ nên dùng cho việc này, **không dùng để biến Prometheus thành Push**, vì:

- Số cũ nằm lại mãi tới khi có ai xóa. Job hỏng từ tuần trước mà nhìn vẫn như bình thường. Phải đẩy kèm thời điểm chạy xong gần nhất và cảnh báo khi quá cũ: `time() - backup_last_success_timestamp_seconds > 90000`.
- Mất `up` của từng service: `up` lúc này chỉ nói Pushgateway còn sống.
- Mọi thứ dồn vào một chỗ, chỗ đó chết là mất hết.

Trường hợp khác cũng hợp Push: thiết bị nằm sau NAT hoặc tường lửa mà Prometheus không gọi vào được. Khi đó đặt một Prometheus (chế độ agent) ở bên trong, cào tại chỗ rồi gửi ra bằng `remote_write`.

## 5. Bảng so sánh

| Tiêu chí | Pull (Prometheus) | Push (DataDog, Telegraf, CloudWatch) |
|---|---|---|
| Server giám sát chết | Backend không ảnh hưởng, mất số liệu quãng đó | Phía gửi phải xếp hàng, gửi lại hoặc bỏ |
| Ai điều khiển nhịp | Server, chỉnh một chỗ | Từng service/agent |
| Nguy cơ dội tải vào server | Thấp | Cao hơn, cần hàng đợi hoặc giới hạn |
| Phát hiện service chết | Có sẵn `up == 0` | Phải suy ra từ việc im lặng |
| Auto-scaling | Cần Service Discovery | Dễ: bật lên là gửi |
| Job chạy vài giây | **Yếu**, cần Pushgateway | Mạnh |
| Service sau NAT/tường lửa | **Yếu**, Prometheus phải gọi vào được | Mạnh, chỉ cần gọi ra ngoài |
| Tự kiểm tra | Mở `/metrics` bằng trình duyệt là thấy | Phải xem ở phía server |
| Bảo mật | Mỗi service mở một endpoint, phải che lại | Service giữ khóa/địa chỉ của server |
| Quy mô rất lớn | Một máy có giới hạn, phải chia nhỏ hoặc dùng Thanos/Mimir | Nhà cung cấp lo, trả tiền theo lượng |
| Ghi từng sự kiện, từng giao dịch | Không hợp, chỉ có số tổng theo chu kỳ | Hợp hơn |

## 6. Kết luận

Với hệ thống 1000 microservice chạy lâu dài, có Kubernetes/Consul/Eureka, **chọn Pull là hợp lý**: Backend không phụ thuộc server giám sát, biết ngay service nào chết, và auto-scaling đã có Service Discovery lo. Hai chỗ yếu thật là job ngắn và service sau NAT thì bù bằng Pushgateway và `remote_write`, không cần bỏ cả kiến trúc.

Nên đổi ý nếu phần lớn hệ thống là hàm serverless/job vài giây, hoặc thiết bị nằm rải rác sau NAT. Lúc đó Push hợp hơn.

## Kiểm tra

`./test.sh` chạy phần [`demo/`](demo), kết quả ở [`test-output.txt`](test-output.txt): tăng giảm 2 → 6 → 1 container; cronjob đẩy số rồi bị xóa, Prometheus vẫn lấy được; số cũ vẫn nằm lại trong Pushgateway; container bị treo thì `up` về 0.

Trong demo, `node-exporter` đóng vai microservice cho nhẹ. Mẫu Eureka/Consul/Kubernetes chỉ mới kiểm cú pháp bằng `promtool`, **chưa chạy với cụm thật**. Chưa thử tới 1000 service. Phần so với DataDog, Telegraf, CloudWatch là phân tích, không phải đo đạc.
