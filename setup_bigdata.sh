#!/usr/bin/env bash

# ==========================================
#   Big Data Stack Auto-Setup & Verifier
# ==========================================

INSTALL_DIR="/opt"
DOWNLOAD_DIR="/tmp/bigdata_downloads"
MAX_RETRIES=3

HADOOP_VER="3.4.1"
SPARK_VER="4.3.0"
KAFKA_VER="3.4.0"
ZK_VER="3.9.7"

HADOOP_URL="https://archive.apache.org/dist/hadoop/common/hadoop-${HADOOP_VER}/hadoop-${HADOOP_VER}.tar.gz"
SPARK_URL="https://archive.apache.org/dist/spark/spark-${SPARK_VER}/spark-${SPARK_VER}-bin-hadoop3.tgz"
KAFKA_URL="https://archive.apache.org/dist/kafka/${KAFKA_VER}/kafka_2.13-${KAFKA_VER}.tgz"
ZK_URL="https://archive.apache.org/dist/zookeeper/zookeeper-${ZK_VER}/apache-zookeeper-${ZK_VER}-bin.tar.gz"

mkdir -p "$DOWNLOAD_DIR"

# Detect JAVA_HOME if not set
if [ -z "$JAVA_HOME" ]; then
    JAVA_BIN=$(command -v java)
    if [ -n "$JAVA_BIN" ]; then
        export JAVA_HOME=$(dirname "$(dirname "$(readlink -f "$JAVA_BIN")")")
    else
        echo "[ERROR] Java is not installed. Please install OpenJDK 11 or 17 first (e.g., sudo apt install openjdk-17-jdk)."
        exit 1
    fi
fi

# Download & Extract Function
install_component() {
    local name="$1"
    local url="$2"
    local archive_file="$DOWNLOAD_DIR/$(basename "$url")"
    local target_dir="$3"

    echo "[*] Downloading $name..."
    rm -f "$archive_file"
    wget -q --show-progress -O "$archive_file" "$url"

    if [ $? -ne 0 ] || [ ! -s "$archive_file" ]; then
        echo "[!] Download failed for $name."
        return 1
    fi

    echo "[*] Extracting $name to $target_dir..."
    sudo rm -rf "$target_dir"
    sudo mkdir -p "$target_dir"
    sudo tar -xzf "$archive_file" -C "$target_dir" --strip-components=1

    if [ $? -ne 0 ]; then
        echo "[!] Extraction failed for $name."
        return 1
    fi
    return 0
}

# Individual Verification Functions
check_hadoop() {
    "$INSTALL_DIR/hadoop/bin/hadoop" version 2>/dev/null | grep -q "Hadoop $HADOOP_VER"
}

check_spark() {
    "$INSTALL_DIR/spark/bin/pyspark" --version 2>&1 | grep -q "version $SPARK_VER"
}

check_kafka() {
    "$INSTALL_DIR/kafka/bin/kafka-topics.sh" --version 2>/dev/null | grep -q "$KAFKA_VER"
}

check_zookeeper() {
    "$INSTALL_DIR/zookeeper/bin/zkServer.sh" version 2>/dev/null | grep -q "$ZK_VER"
}

# Setup Configurations & Environment Variables
configure_stack() {
    # Set JAVA_HOME in hadoop-env.sh
    if [ -f "$INSTALL_DIR/hadoop/etc/hadoop/hadoop-env.sh" ]; then
        sudo sed -i "s|^# export JAVA_HOME=.*|export JAVA_HOME=$JAVA_HOME|" "$INSTALL_DIR/hadoop/etc/hadoop/hadoop-env.sh"
    fi

    # Create zoo.cfg from sample if missing
    if [ -f "$INSTALL_DIR/zookeeper/conf/zoo_sample.cfg" ] && [ ! -f "$INSTALL_DIR/zookeeper/conf/zoo.cfg" ]; then
        sudo cp "$INSTALL_DIR/zookeeper/conf/zoo_sample.cfg" "$INSTALL_DIR/zookeeper/conf/zoo.cfg"
        sudo mkdir -p /var/lib/zookeeper
        sudo sed -i "s|^dataDir=.*|dataDir=/var/lib/zookeeper|" "$INSTALL_DIR/zookeeper/conf/zoo.cfg"
    fi

    # Install pyspark python package matching version if pip is available
    if command -v pip3 >/dev/null 2>&1; then
        pip3 show pyspark >/dev/null 2>&1 || pip3 install -q "pyspark==${SPARK_VER}"
    fi

    # Add environment variables to ~/.bashrc if not already added
    if ! grep -q "# BIG_DATA_STACK_ENV" ~/.bashrc; then
        cat <<EOF >> ~/.bashrc

# BIG_DATA_STACK_ENV
export JAVA_HOME=$JAVA_HOME
export HADOOP_HOME=$INSTALL_DIR/hadoop
export SPARK_HOME=$INSTALL_DIR/spark
export KAFKA_HOME=$INSTALL_DIR/kafka
export ZOOKEEPER_HOME=$INSTALL_DIR/zookeeper
export PATH=\$PATH:\$HADOOP_HOME/bin:\$HADOOP_HOME/sbin:\$SPARK_HOME/bin:\$KAFKA_HOME/bin:\$ZOOKEEPER_HOME/bin
EOF
    fi

    export HADOOP_HOME="$INSTALL_DIR/hadoop"
    export SPARK_HOME="$INSTALL_DIR/spark"
    export KAFKA_HOME="$INSTALL_DIR/kafka"
    export ZOOKEEPER_HOME="$INSTALL_DIR/zookeeper"
    export PATH="$PATH:$HADOOP_HOME/bin:$HADOOP_HOME/sbin:$SPARK_HOME/bin:$KAFKA_HOME/bin:$ZOOKEEPER_HOME/bin"
}

# ==========================================
#   Main Install + Verify + Retry Loop
# ==========================================
attempt=1
while [ $attempt -le $MAX_RETRIES ]; do
    echo "------------------------------------------"
    echo "Setup & Verification Pass: $attempt / $MAX_RETRIES"
    echo "------------------------------------------"

    check_hadoop    || install_component "Hadoop $HADOOP_VER" "$HADOOP_URL" "$INSTALL_DIR/hadoop"
    check_spark     || install_component "Spark/PySpark $SPARK_VER" "$SPARK_URL" "$INSTALL_DIR/spark"
    check_kafka     || install_component "Kafka $KAFKA_VER" "$KAFKA_URL" "$INSTALL_DIR/kafka"
    check_zookeeper || install_component "ZooKeeper $ZK_VER" "$ZK_URL" "$INSTALL_DIR/zookeeper"

    configure_stack

    # Verify all four after setup
    if check_hadoop && check_spark && check_kafka && check_zookeeper; then
        echo ""
        echo "[SUCCESS] All components installed and verified!"
        break
    else
        echo "[WARNING] One or more components failed verification. Retrying..."
        attempt=$((attempt + 1))
    fi
done

# ==========================================
#   Final Version Report
# ==========================================
echo ""
echo "=========================================="
echo "   Big Data Stack Version Check"
echo "=========================================="
echo -n "Hadoop    : "
"$INSTALL_DIR/hadoop/bin/hadoop" version 2>/dev/null | head -n 1 || echo "Not found"

echo -n "PySpark   : "
"$INSTALL_DIR/spark/bin/pyspark" --version 2>&1 | grep -m 1 "version" | sed 's/^[[:space:]]*//' || echo "Not found"

echo -n "Kafka     : "
"$INSTALL_DIR/kafka/bin/kafka-topics.sh" --version 2>/dev/null | head -n 1 || echo "Not found"

echo -n "ZooKeeper : "
"$INSTALL_DIR/zookeeper/bin/zkServer.sh" version 2>/dev/null | grep -i "ZooKeeper" | head -n 1 | sed 's/^[[:space:]]*//' || echo "Not found"
echo "=========================================="
echo "Run 'source ~/.bashrc' to activate commands in your current terminal."
