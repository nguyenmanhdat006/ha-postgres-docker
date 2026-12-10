FROM postgres:16-bookworm

# Install Python and required packages
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    curl \
    && rm -rf /var/lib/apt/lists/*

# Install Patroni and its dependencies (pinned versions)
# --break-system-packages: Debian bookworm blocks pip installs into system Python by default
RUN pip3 install --no-cache-dir --break-system-packages \
    "patroni[etcd3]==4.1.5" \
    "psycopg2-binary==2.9.13"

# Let patronictl find the config file without -c
ENV PATRONICTL_CONFIG_FILE=/etc/patroni/patroni.yml

# Create necessary directories
RUN mkdir -p /etc/patroni /var/lib/postgresql/data \
    && chown -R postgres:postgres /etc/patroni /var/lib/postgresql \
    && chmod 700 /var/lib/postgresql/data

# Copy the Patroni configuration file
COPY patroni.yml /etc/patroni/patroni.yml

# Set the user to postgres
USER postgres

# Expose PostgreSQL port and Patroni REST API port
EXPOSE 5432 8008

# Set the entrypoint for the container
ENTRYPOINT ["patroni", "/etc/patroni/patroni.yml"]
