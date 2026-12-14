# PostgreSQL High Availability với Patroni, etcd và HAProxy (Docker, 2 server)

Cụm PostgreSQL có tính sẵn sàng cao chạy bằng Docker Compose trên 2 server:

- **PostgreSQL 16.16** (image `postgres:16.16-trixie` chính thức) + **Patroni 4.1.5**: 3 node (1 Leader, 2 Replica)
- **etcd 3.6.17**: 3 thành viên, lưu trạng thái cụm và khóa Leader
- **HAProxy 2.8.33**: 2 instance (mỗi server một), điểm kết nối cho ứng dụng

---

## 1. Kiến trúc

| Máy | Container | Cổng |
|---|---|---|
| **Server A** | etcd1, etcd3, postgres1, postgres3, haproxy | 2379–2382, 5432, 5433, 8008, 8009, 5000, 5001, 7000 |
| **Server B** | etcd2, postgres2, haproxy | 2379, 2380, 5432, 8008, 5000, 5001, 7000 |

- Mọi container dùng mạng của máy (`network_mode: host`), các node gọi nhau bằng **IP server**.
- Trên Server A có 2 PostgreSQL và 2 etcd nên dùng cổng khác nhau: postgres3 dùng 5433/8009, etcd3 dùng 2381/2382.
- Mỗi container `postgresX` chạy cả Patroni và PostgreSQL: Patroni là tiến trình chính, tự khởi động và điều khiển PostgreSQL.

### Vai trò các cổng

| Cổng | Dịch vụ | Ai dùng |
|---|---|---|
| 5000 | HAProxy, đọc/ghi (luôn tới Leader) | Ứng dụng |
| 5001 | HAProxy, chỉ đọc (chia đều cho Replica) | Ứng dụng, báo cáo |
| 7000 | Trang thống kê HAProxy | Quản trị |
| 5432, 5433 | PostgreSQL | HAProxy, nhân bản giữa các node |
| 8008, 8009 | REST API Patroni | HAProxy kiểm tra vai trò node, patronictl |
| 2379, 2381 | etcd client | Patroni |
| 2380, 2382 | etcd peer | Các thành viên etcd với nhau |

### Khả năng chịu lỗi

etcd chỉ hoạt động khi còn ít nhất 2/3 thành viên. Server A giữ 2 thành viên (etcd1, etcd3):

| Sự cố | Kết quả |
|---|---|
| Một container PostgreSQL lỗi | Tự failover sang node khác |
| **Server B chết** | Còn 2/3 etcd: tự failover sang node trên Server A |
| **Server A chết** | Còn 1/3 etcd: cụm **ngừng nhận ghi** cho đến khi Server A chạy lại hoặc phục hồi tay |

Dữ liệu không mất khi một server chết, vì mỗi node giữ một bản đầy đủ. Nhân bản đang ở chế độ bất đồng bộ (`async`),
nên khi Leader chết đột ngột có thể mất vài giao dịch cuối chưa kịp gửi sang Replica.

---

## 2. Cấu trúc thư mục

```
postgres-ha-cluster/
├── docker-compose.yml      # Một file cho cả 2 server, chia theo profile
├── .env.example            # Mẫu cấu hình: IP, mật khẩu, profile, phiên bản image
├── etcd/
│   └── etcd.env            # Thiết lập chung của etcd
├── patroni/
│   ├── Dockerfile          # postgres chính thức (Debian 13) + Patroni từ kho PGDG (apt)
│   └── patroni.yml         # Cấu hình Patroni dùng chung cho 3 node
├── haproxy/
│   └── haproxy.cfg         # Cổng 5000, 5001, 7000
└── scripts/
    ├── health-check.sh     # Kiểm tra toàn bộ cụm
    └── manage-cluster.sh   # Các thao tác quản trị
```

---

## 3. Yêu cầu

| Hạng mục | Yêu cầu |
|---|---|
| Hệ điều hành | Ubuntu 24.04 (hoặc Linux bất kỳ có Docker) |
| Docker | Docker Engine 24+ và Docker Compose v2 (2.20+) |
| Tài nguyên | Server A: tối thiểu 2 CPU, 4 GB RAM. Server B: tối thiểu 2 CPU, 2 GB RAM |
| Mạng | 2 server thông nhau ở các cổng trong mục 1. Ứng dụng tới được cổng 5000, 5001 của cả 2 server |
| Internet | Cần khi build lần đầu: tải image `postgres:16.16-trixie`, `haproxy:2.8.33`, `etcd:v3.6.17` và cài Patroni từ kho PGDG bằng `apt` |
| Cổng trống | Các cổng trong mục 1 chưa bị dịch vụ khác chiếm (PostgreSQL, etcd, HAProxy cài trực tiếp...) |

---

## 4. Cài đặt

### 4.1. Cài Docker (cả 2 server)

```bash
sudo apt update
sudo apt install -y docker.io docker-compose-v2
sudo usermod -aG docker $USER      # đăng xuất rồi đăng nhập lại để có hiệu lực
docker --version
docker compose version
```

Nếu trên máy đã có PostgreSQL, etcd, Patroni hoặc HAProxy cài trực tiếp, dừng chúng trước để giải phóng cổng:

```bash
sudo systemctl disable --now postgresql patroni etcd haproxy 2>/dev/null
sudo ss -tlnp | grep -E ':(5432|5433|8008|8009|2379|2380|2381|2382|5000|5001|7000) ' || echo "Cac cong da trong"
```

### 4.2. Chép mã nguồn lên server (cả 2 server)

Từ máy Windows (PowerShell):

```powershell
scp -r C:\duong\dan\postgres-ha-cluster <user>@<IP_SERVER_A>:/home/<user>/
scp -r C:\duong\dan\postgres-ha-cluster <user>@<IP_SERVER_B>:/home/<user>/
```

Trên mỗi server, chuẩn hóa quyền và kiểm tra ký tự xuống dòng (file từ Windows có thể bị CRLF):

```bash
cd /home/<user>/postgres-ha-cluster
find . -type d -exec chmod 755 {} \;
find . -type f -exec chmod 644 {} \;
chmod +x scripts/*.sh
grep -lr $'\r' . || echo "Khong co CRLF"
```

Nếu lệnh cuối in ra tên file, chuyển các file đó về định dạng Linux:

```bash
grep -lr $'\r' . | xargs sed -i 's/\r$//'
```

### 4.3. Cấu hình `.env` (cả 2 server)

```bash
cp .env.example .env
```

File `.env` **giống nhau trên 2 server**, chỉ khác dòng `COMPOSE_PROFILES`:

| Biến | Ý nghĩa | Ví dụ |
|---|---|---|
| `COMPOSE_PROFILES` | Vai trò của máy này | Server A: `server-a,witness` · Server B: `server-b` |
| `SERVER_A_IP` | IP Server A | `192.168.253.13` |
| `SERVER_B_IP` | IP Server B | `192.168.253.12` |
| `WITNESS_IP` | IP máy chạy etcd3 (mặc định là Server A) | `192.168.253.13` |
| `PATRONI_SCOPE` | Tên cụm | `postgres_ha_vnpt_cluster` |
| `PATRONI_NAMESPACE` | Thư mục gốc của cụm trên etcd | `postgres_ha_vnpt` |
| `PATRONI_SUPERUSER_PASSWORD` | Mật khẩu user `postgres` | |
| `PATRONI_REPLICATION_PASSWORD` | Mật khẩu user `replicator` (nhân bản) | |
| `HAPROXY_STATS_USER`, `HAPROXY_STATS_PASSWORD` | Tài khoản trang thống kê | |
| `ETCD_IMAGE`, `PATRONI_IMAGE`, `HAPROXY_IMAGE` | Phiên bản image | |

Lưu ý:
- Mật khẩu **không dùng ký tự `$` và dấu nháy**.
- Mật khẩu chỉ được áp dụng **khi khởi tạo cụm lần đầu**. Đổi mật khẩu về sau phải đổi trong database (`ALTER ROLE`) và sửa `.env` trên cả 2 server.
- IP chỉ khai báo trong `.env`, không có IP nào ghi cứng ở file khác.

Trên **Server B**, đổi vai trò:

```bash
sed -i 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=server-b/' .env
```

Kiểm tra đúng vai trò trước khi khởi động:

```bash
docker compose config --services
```

| Máy | Danh sách đúng |
|---|---|
| Server A | `etcd1`, `etcd3`, `postgres1`, `postgres3`, `haproxy-a` |
| Server B | `etcd2`, `postgres2`, `haproxy-b` |

> **Quan trọng:** nếu danh sách sai (ví dụ Server B hiện `etcd1`, `postgres1`), **không được** chạy `docker compose up`.
> Hai máy cùng chạy một vai trò sẽ làm rối cụm etcd và Patroni.

### 4.4. Khởi động lần đầu

| Thứ tự | Máy | Lệnh |
|---|---|---|
| 1 | Server A | `docker compose up -d` |
| 2 | Server B | `docker compose up -d` |

- Lần đầu Docker build image Patroni và tải các image khác, mất vài phút tùy tốc độ mạng.
- Cụm etcd mới chỉ hoạt động khi **cả 3 thành viên** đã kết nối được với nhau. Trong lúc chờ Server B,
  Patroni trên Server A báo `Detected Etcd version 3.0.0 is lower than 3.1.0`. Đây là bình thường, sẽ tự hết khi Server B lên.
- Patroni tự khởi tạo cụm (bootstrap): node đầu tiên giành được khóa trên etcd chạy `initdb` và làm Leader,
  các node còn lại tự sao chép dữ liệu (`pg_basebackup`) và làm Replica. Không cần bước khởi tạo thủ công.

### 4.5. Kiểm tra

Đợi khoảng 1 phút sau khi cả 2 server lên, chạy trên Server A hoặc B:

```bash
docker exec postgres1 patronictl list      # trên Server B dùng: docker exec postgres2 patronictl list
```

Kết quả đúng: 1 node `Leader` (`running`), 2 node `Replica` (`streaming`), cùng TL, Lag = 0.

```
| Member    | Host                | Role    | State     | TL | Lag |
| postgres1 | 192.168.253.13:5432 | Leader  | running   |  1 |     |
| postgres2 | 192.168.253.12:5432 | Replica | streaming |  1 |   0 |
| postgres3 | 192.168.253.13:5433 | Replica | streaming |  1 |   0 |
```

Kiểm tra toàn bộ cụm:

```bash
./scripts/health-check.sh
```

Kết quả đúng: tất cả các mục `PASS`, dòng cuối `All health checks passed!`.

### 4.6. Tạo user và database cho ứng dụng

```bash
./scripts/manage-cluster.sh connect
```

```sql
CREATE ROLE app LOGIN PASSWORD '<mat_khau>';
CREATE DATABASE appdb OWNER app;
\q
```

Lệnh chạy qua HAProxy cổng 5000 nên luôn ghi vào Leader, và tự nhân bản sang các Replica.

---

## 5. Sử dụng

### 5.1. Kết nối từ ứng dụng

Ứng dụng khai báo **cả 2 HAProxy** để khi một server chết vẫn kết nối được qua server còn lại:

| Thư viện | Chuỗi kết nối |
|---|---|
| libpq (psql, Python, PHP, Go...) | `host=<IP_A>,<IP_B> port=5000,5000 dbname=appdb user=app connect_timeout=3 target_session_attrs=read-write` |
| Java JDBC | `jdbc:postgresql://<IP_A>:5000,<IP_B>:5000/appdb?targetServerType=primary&connectTimeout=3` |
| .NET Npgsql | `Host=<IP_A>,<IP_B>;Port=5000;Database=appdb;Username=app;Timeout=3` |

- Cổng **5000** cho đọc và ghi, cổng **5001** cho truy vấn chỉ đọc.
- `connect_timeout` ngắn (2–3 giây) giúp chuyển nhanh sang HAProxy còn lại khi một server không phản hồi.
- Kết nối đang mở sẽ bị ngắt khi failover. Ứng dụng (hoặc connection pool) phải tự kết nối lại.

### 5.2. Trang thống kê HAProxy

Mở `http://<IP_A>:7000/` hoặc `http://<IP_B>:7000/`, đăng nhập bằng `HAPROXY_STATS_USER` / `HAPROXY_STATS_PASSWORD`.

- Khối `postgres_primary`: chỉ Leader màu xanh (`L7OK/200`), các node khác màu đỏ (`L7STS/503`). Đây là đúng thiết kế.
- Khối `postgres_replicas`: các Replica màu xanh, Leader màu đỏ.

### 5.3. Lệnh quản trị

Chạy trong thư mục dự án trên Server A hoặc B:

| Việc | Lệnh |
|---|---|
| Xem tất cả lệnh | `./scripts/manage-cluster.sh help` |
| Trạng thái cụm | `./scripts/manage-cluster.sh status` |
| Kiểm tra toàn bộ cụm | `./scripts/health-check.sh` |
| Kết nối psql (đọc/ghi) | `./scripts/manage-cluster.sh connect` |
| Kết nối psql (chỉ đọc) | `./scripts/manage-cluster.sh connect 5001` |
| Kết nối bằng user ứng dụng | `./scripts/manage-cluster.sh connect 5000 app appdb` |
| Xem cấu hình cụm | `./scripts/manage-cluster.sh config` |
| Sửa cấu hình cụm | `./scripts/manage-cluster.sh edit-config` |
| Chuyển Leader có kế hoạch | `./scripts/manage-cluster.sh switchover` |
| Thử failover | `./scripts/manage-cluster.sh failover` (chạy trên server đang có Leader) |
| Dựng lại một Replica hỏng | `./scripts/manage-cluster.sh reinit postgres3` |
| Xem log | `./scripts/manage-cluster.sh logs postgres1` hoặc `docker logs -f postgres1` |

### 5.4. Thay đổi cấu hình

| Sửa gì | Áp dụng bằng |
|---|---|
| Tham số PostgreSQL (`shared_buffers`, `max_connections`...) | `./scripts/manage-cluster.sh edit-config` |
| `pg_hba` | `./scripts/manage-cluster.sh edit-config` |
| `haproxy/haproxy.cfg` | `docker compose restart haproxy-a` (Server A) hoặc `haproxy-b` (Server B) |
| `patroni/Dockerfile` | Build lại từng node, **Replica trước, Leader sau**: `docker compose up -d --build --no-deps postgres3` ... |
| `.env` | `docker compose up -d --no-deps <service>` cho từng service bị ảnh hưởng |

- **Không** sửa `postgresql.conf` hay dùng `ALTER SYSTEM`. Patroni sẽ ghi đè hoặc làm lệch cấu hình giữa các node.
- Tham số cần khởi động lại (`shared_buffers`, `max_connections`...) sẽ hiện `Pending restart` trong `patronictl list`.
  Khởi động lại từng node bằng `docker exec -it postgres1 patronictl restart <PATRONI_SCOPE>`.
- Khi khởi động lại hay build lại **một** service, luôn thêm `--no-deps`. Nếu không, Docker Compose có thể tạo lại
  cả các service mà nó phụ thuộc (ví dụ HAProxy kéo theo postgres1), gây failover ngoài ý muốn.

### 5.5. Dừng, khởi động, xóa

Các lệnh dưới chỉ tác động lên **máy đang chạy lệnh**:

| Việc | Lệnh |
|---|---|
| Dừng dịch vụ (giữ dữ liệu) | `docker compose down` |
| Khởi động lại sau khi dừng | `docker compose up -d` |
| Xóa sạch để làm lại (**mất dữ liệu**) | `docker compose down -v` |
| Xóa cả image | `docker compose down -v --rmi all` |

Muốn dựng lại cụm từ đầu: chạy `docker compose down -v` trên **cả 2 server**, rồi làm lại mục 4.4.

---

## 6. Xử lý sự cố

| Hiện tượng | Nguyên nhân | Cách xử lý |
|---|---|---|
| Patroni báo `Detected Etcd version 3.0.0 is lower than 3.1.0` | Cụm etcd mới chưa đủ 3 thành viên | Khởi động server còn lại |
| HAProxy báo `could not resolve address` | `haproxy.cfg` dùng tên container thay vì IP | Kiểm tra `haproxy/haproxy.cfg` dùng `${SERVER_A_IP}`, `${SERVER_B_IP}` |
| Cụm mới dùng dữ liệu của lần chạy trước | Volume cũ còn lại | `docker compose down -v` rồi khởi động lại |
| `docker compose config --services` ra sai danh sách | `COMPOSE_PROFILES` trong `.env` sai | Sửa `.env` trước khi `up` |
| Replica hiện `running` mãi không lên `streaming` | Không kết nối được tới Leader | Xem `docker logs postgresX`, kiểm tra mạng và mật khẩu `replicator` |
| Failover xảy ra khi không ai chủ động | Container Leader bị tạo lại hoặc khởi động lại | Xem `docker exec postgres1 patronictl history` và thời gian chạy trong `docker ps` |
| Script báo `$'\r': command not found` | File bị CRLF do sửa trên Windows | `sed -i 's/\r$//' scripts/*.sh` |

### Khi Server A chết

postgres2 trên Server B vẫn còn đủ dữ liệu nhưng chuyển sang chỉ đọc, vì chỉ còn 1/3 etcd.

- **Cách 1 (khuyến nghị):** khởi động lại Server A. Cụm tự hoạt động lại, không cần thao tác gì.
- **Cách 2:** nếu Server A hỏng lâu, phục hồi tay trên Server B bằng cách dựng lại etcd2 thành cụm 1 thành viên
  (`--force-new-cluster`) để Patroni trên Server B lấy được khóa Leader. Cần thực hiện theo quy trình riêng.

### Mở rộng: thêm máy thứ ba cho etcd

Để chịu được việc **bất kỳ** server nào chết, chuyển etcd3 sang một máy thứ ba (chỉ cần 1 CPU, 512 MB RAM):

1. Trên máy mới: cài Docker, chép mã nguồn, đặt `COMPOSE_PROFILES=witness`.
2. Đổi `WITNESS_IP` trong `.env` trên cả 3 máy thành IP máy mới.
3. Trên Server A: bỏ `witness` khỏi `COMPOSE_PROFILES`.
4. Chuyển thành viên etcd3 sang máy mới (`etcdctl member remove` rồi `member add`, khởi động etcd3 với `ETCD_INITIAL_CLUSTER_STATE=existing`).