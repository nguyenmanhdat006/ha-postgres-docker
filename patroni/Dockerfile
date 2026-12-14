FROM postgres:16.16-trixie

# Install Patroni from the PGDG apt repository (pinned version)
RUN apt-get update && apt-get install -y --no-install-recommends \
    "patroni=4.1.5-*" \
    python3-etcd \
    curl \
    && rm -rf /var/lib/apt/lists/*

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
