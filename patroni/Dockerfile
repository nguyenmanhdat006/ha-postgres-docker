# Debian 13 - dùng alpine thì không có apt
FROM postgres:15.20-trixie 

# Cài Patroni từ kho PGDG
RUN apt-get update && apt-get install -y --no-install-recommends \
    "patroni=4.1.5-*" \
    python3-etcd \
    curl \
    && rm -rf /var/lib/apt/lists/*

# patronictl tự tìm file cấu hình
ENV PATRONICTL_CONFIG_FILE=/etc/patroni/patroni.yml

# Tạo thư mục, giao cho user postgres
RUN mkdir -p /etc/patroni /var/lib/postgresql/data \
    && chown -R postgres:postgres /etc/patroni /var/lib/postgresql \
    && chmod 700 /var/lib/postgresql/data

# Chép cấu hình mặc định vào image
COPY patroni.yml /etc/patroni/patroni.yml

# Container chạy bằng user postgres, không phải root
USER postgres

EXPOSE 5432 8008

# Lệnh sẽ chạy khi container khởi động, chỉ chạy mỗi patroni vì patroni sẽ tự quản lý life-cycle của postgres
ENTRYPOINT ["patroni", "/etc/patroni/patroni.yml"]
