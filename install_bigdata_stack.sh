#!/usr/bin/env bash
# Idempotent Big Data stack installer for Ubuntu / WSL2.
# Installs Hadoop 3.4.1, Spark/PySpark 4.3.0, Kafka 3.4.0, ZooKeeper 3.9.7.
set -Eeuo pipefail

HADOOP_VERSION="${HADOOP_VERSION:-3.4.1}"
SPARK_VERSION="${SPARK_VERSION:-4.3.0}"
KAFKA_VERSION="${KAFKA_VERSION:-3.4.0}"
ZK_VERSION="${ZK_VERSION:-3.9.7}"
SCALA_VERSION="${SCALA_VERSION:-2.13}"
JAVA_PACKAGE="${JAVA_PACKAGE:-openjdk-17-jdk}"
BASE="${BIGDATA_HOME:-$HOME/bigdata-stack}"
DOWNLOADS="$BASE/downloads"
LOG="$BASE/install.log"
mkdir -p "$DOWNLOADS" "$BASE"
exec > >(tee -a "$LOG") 2>&1

say(){ printf '\n\033[1;34m[%s]\033[0m %s\n' "$(date '+%F %T')" "$*"; }
fail(){ echo "ERROR: $*" >&2; exit 1; }
retry(){ local attempts="$1"; shift; local n=1; until "$@"; do
  if (( n >= attempts )); then fail "Command failed after $n attempts: $*"; fi
  say "Attempt $n failed; retrying in $((n*5)) seconds..."; sleep $((n*5)); ((n++))
 done; }

# Download safely: resume partial transfers, retry transient failures, validate archive.
download(){ local url="$1" out="$2"; local ok=0
  for attempt in 1 2 3 4 5; do
    say "Downloading (attempt $attempt/5): $url"
    if curl -fL --connect-timeout 30 --max-time 0 --speed-time 90 --speed-limit 1024 --retry 3 --retry-delay 5 --retry-all-errors -C - "$url" -o "$out"; then
      if tar -tzf "$out" >/dev/null 2>&1; then ok=1; break; fi
    fi
    rm -f "$out"; sleep $((attempt*5))
  done
  (( ok == 1 )) || fail "Could not download/validate $url"
}

install_archive(){ local name="$1" url="$2" archive="$3" target="$4"
  if [[ -x "$target/bin/hadoop" || -x "$target/bin/spark-submit" || -x "$target/bin/kafka-server-start.sh" || -x "$target/bin/zkServer.sh" ]]; then
    say "$name already appears installed at $target; keeping it."
    return
  fi
  download "$url" "$DOWNLOADS/$archive"
  local tmp="$BASE/.extract-$name"; rm -rf "$tmp"; mkdir -p "$tmp"
  tar -xzf "$DOWNLOADS/$archive" -C "$tmp" --no-same-owner
  local extracted; extracted="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n1)"
  [[ -n "$extracted" ]] || fail "Archive $archive did not contain an expected directory"
  rm -rf "$target"; mv "$extracted" "$target"; rm -rf "$tmp"
  say "$name installed at $target"
}

say "Installing OS dependencies"
export DEBIAN_FRONTEND=noninteractive
retry 3 sudo apt-get update -y
retry 3 sudo apt-get install -y "$JAVA_PACKAGE" python3 python3-pip python3-venv python3-dev curl wget tar gzip rsync openssh-client openssh-server netcat-openbsd procps

JAVA_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
[[ -x "$JAVA_HOME/bin/java" ]] || fail "Java 17 not found after package installation"
java -version

install_archive Hadoop "https://archive.apache.org/dist/hadoop/common/hadoop-$HADOOP_VERSION/hadoop-$HADOOP_VERSION.tar.gz" "hadoop-$HADOOP_VERSION.tar.gz" "$BASE/hadoop"
install_archive Spark "https://archive.apache.org/dist/spark/spark-$SPARK_VERSION/spark-$SPARK_VERSION-bin-hadoop3.tgz" "spark-$SPARK_VERSION-bin-hadoop3.tgz" "$BASE/spark"
install_archive Kafka "https://archive.apache.org/dist/kafka/$KAFKA_VERSION/kafka_$SCALA_VERSION-$KAFKA_VERSION.tgz" "kafka_$SCALA_VERSION-$KAFKA_VERSION.tgz" "$BASE/kafka"
install_archive ZooKeeper "https://archive.apache.org/dist/zookeeper/zookeeper-$ZK_VERSION/apache-zookeeper-$ZK_VERSION-bin.tar.gz" "apache-zookeeper-$ZK_VERSION-bin.tar.gz" "$BASE/zookeeper"

# Stable symlinks are the paths used by all configuration below.
HADOOP_HOME="$BASE/hadoop"; SPARK_HOME="$BASE/spark"; KAFKA_HOME="$BASE/kafka"; ZOOKEEPER_HOME="$BASE/zookeeper"
mkdir -p "$BASE/data/hdfs/namenode" "$BASE/data/hdfs/datanode" "$BASE/data/zookeeper" "$BASE/data/kafka" "$BASE/logs"

say "Configuring Hadoop pseudo-distributed HDFS"
mkdir -p "$HADOOP_HOME/etc/hadoop"
cat > "$HADOOP_HOME/etc/hadoop/core-site.xml" <<EOF
<?xml version="1.0"?>
<configuration>
  <property><name>fs.defaultFS</name><value>hdfs://localhost:9000</value></property>
  <property><name>hadoop.tmp.dir</name><value>$BASE/data/hadoop-tmp</value></property>
</configuration>
EOF
cat > "$HADOOP_HOME/etc/hadoop/hdfs-site.xml" <<EOF
<?xml version="1.0"?>
<configuration>
  <property><name>dfs.replication</name><value>1</value></property>
  <property><name>dfs.namenode.name.dir</name><value>file://$BASE/data/hdfs/namenode</value></property>
  <property><name>dfs.datanode.data.dir</name><value>file://$BASE/data/hdfs/datanode</value></property>
</configuration>
EOF
cat > "$HADOOP_HOME/etc/hadoop/mapred-site.xml" <<'EOF'
<?xml version="1.0"?>
<configuration><property><name>mapreduce.framework.name</name><value>yarn</value></property></configuration>
EOF
cat > "$HADOOP_HOME/etc/hadoop/yarn-site.xml" <<'EOF'
<?xml version="1.0"?>
<configuration>
 <property><name>yarn.nodemanager.aux-services</name><value>mapreduce_shuffle</value></property>
 <property><name>yarn.nodemanager.env-whitelist</name><value>JAVA_HOME,HADOOP_COMMON_HOME,HADOOP_HDFS_HOME,HADOOP_CONF_DIR,HADOOP_YARN_HOME,HADOOP_MAPRED_HOME</value></property>
</configuration>
EOF
cat > "$HADOOP_HOME/etc/hadoop/workers" <<'EOF'
localhost
EOF
# Ensure Hadoop scripts use the detected JDK.
grep -q '^export JAVA_HOME=' "$HADOOP_HOME/etc/hadoop/hadoop-env.sh" 2>/dev/null \
  && sed -i "s|^export JAVA_HOME=.*|export JAVA_HOME=$JAVA_HOME|" "$HADOOP_HOME/etc/hadoop/hadoop-env.sh" \
  || echo "export JAVA_HOME=$JAVA_HOME" >> "$HADOOP_HOME/etc/hadoop/hadoop-env.sh"

say "Configuring ZooKeeper"
cat > "$ZOOKEEPER_HOME/conf/zoo.cfg" <<EOF
 tickTime=2000
 dataDir=$BASE/data/zookeeper
 clientPort=2181
 initLimit=10
 syncLimit=5
EOF
sed -i 's/^ //' "$ZOOKEEPER_HOME/conf/zoo.cfg"

say "Configuring Kafka broker (ZooKeeper mode)"
mkdir -p "$KAFKA_HOME/config"
if [[ -f "$KAFKA_HOME/config/server.properties" ]]; then
  cp -n "$KAFKA_HOME/config/server.properties" "$KAFKA_HOME/config/server.properties.original" || true
fi
cat > "$KAFKA_HOME/config/server.properties" <<EOF
broker.id=0
listeners=PLAINTEXT://127.0.0.1:9092
advertised.listeners=PLAINTEXT://127.0.0.1:9092
log.dirs=$BASE/data/kafka
num.partitions=1
default.replication.factor=1
min.insync.replicas=1
zookeeper.connect=127.0.0.1:2181
group.initial.rebalance.delay.ms=0
EOF

say "Configuring Spark"
mkdir -p "$SPARK_HOME/conf"
cat > "$SPARK_HOME/conf/spark-env.sh" <<EOF
export JAVA_HOME="$JAVA_HOME"
export HADOOP_HOME="$HADOOP_HOME"
export HADOOP_CONF_DIR="$HADOOP_HOME/etc/hadoop"
export SPARK_LOCAL_IP=127.0.0.1
EOF
chmod +x "$SPARK_HOME/conf/spark-env.sh"

say "Setting up passwordless localhost SSH for Hadoop"
mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
if [[ ! -f "$HOME/.ssh/id_ed25519" ]]; then ssh-keygen -q -t ed25519 -N '' -f "$HOME/.ssh/id_ed25519"; fi
 touch "$HOME/.ssh/authorized_keys"; chmod 600 "$HOME/.ssh/authorized_keys"
 grep -qF "$(cat "$HOME/.ssh/id_ed25519.pub")" "$HOME/.ssh/authorized_keys" || cat "$HOME/.ssh/id_ed25519.pub" >> "$HOME/.ssh/authorized_keys"
# WSL may not have systemd running; start sshd directly if needed.
sudo mkdir -p /run/sshd
sudo ssh-keygen -A >/dev/null 2>&1 || true
ssh-keyscan -H localhost 127.0.0.1 >> "$HOME/.ssh/known_hosts" 2>/dev/null || true
sudo service ssh start >/dev/null 2>&1 || sudo /usr/sbin/sshd || true

say "Adding environment variables to ~/.bashrc"
MARKER="# >>> BIGDATA-STACK-SETUP >>>"
if ! grep -qF "$MARKER" "$HOME/.bashrc" 2>/dev/null; then
cat >> "$HOME/.bashrc" <<'EOF'
# >>> BIGDATA-STACK-SETUP >>>
export BIGDATA_HOME="$HOME/bigdata-stack"
export JAVA_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
export HADOOP_HOME="$BIGDATA_HOME/hadoop"
export SPARK_HOME="$BIGDATA_HOME/spark"
export KAFKA_HOME="$BIGDATA_HOME/kafka"
export ZOOKEEPER_HOME="$BIGDATA_HOME/zookeeper"
export HADOOP_CONF_DIR="$HADOOP_HOME/etc/hadoop"
export YARN_CONF_DIR="$HADOOP_HOME/etc/hadoop"
export LD_LIBRARY_PATH="$HADOOP_HOME/lib/native:${LD_LIBRARY_PATH:-}"
export PYSPARK_PYTHON="$(command -v python3)"
export PATH="$JAVA_HOME/bin:$HADOOP_HOME/bin:$HADOOP_HOME/sbin:$SPARK_HOME/bin:$SPARK_HOME/sbin:$KAFKA_HOME/bin:$ZOOKEEPER_HOME/bin:$PATH"
# <<< BIGDATA-STACK-SETUP <<<
EOF
fi
export BIGDATA_HOME="$BASE" JAVA_HOME HADOOP_HOME SPARK_HOME KAFKA_HOME ZOOKEEPER_HOME
export HADOOP_CONF_DIR="$HADOOP_HOME/etc/hadoop" YARN_CONF_DIR="$HADOOP_HOME/etc/hadoop"
export PYSPARK_PYTHON="$(command -v python3)"
export PATH="$JAVA_HOME/bin:$HADOOP_HOME/bin:$HADOOP_HOME/sbin:$SPARK_HOME/bin:$SPARK_HOME/sbin:$KAFKA_HOME/bin:$ZOOKEEPER_HOME/bin:$PATH"

say "Installing matching PySpark Python package"
if ! python3 -m pip install --user --break-system-packages --upgrade "pyspark==$SPARK_VERSION"; then
  say "System Python install unavailable; using an isolated virtual environment."
  python3 -m venv "$BASE/venv"
  "$BASE/venv/bin/pip" install --upgrade pip "pyspark==$SPARK_VERSION"
  export PATH="$BASE/venv/bin:$PATH"
fi

say "Formatting NameNode only if this is a fresh HDFS data directory"
if [[ ! -f "$BASE/data/hdfs/namenode/current/VERSION" ]]; then
  hdfs namenode -format -force -nonInteractive
else
  say "Existing NameNode metadata found; preserving it (no format)."
fi

start_if_down(){ local name="$1" port="$2" cmd="$3"; if nc -z 127.0.0.1 "$port" >/dev/null 2>&1; then say "$name already listening on $port"; else say "Starting $name"; eval "$cmd"; fi }

say "Starting ZooKeeper"
if ! nc -z 127.0.0.1 2181 >/dev/null 2>&1; then
  nohup "$ZOOKEEPER_HOME/bin/zkServer.sh" start-foreground > "$BASE/logs/zookeeper.log" 2>&1 &
fi
for i in {1..30}; do nc -z 127.0.0.1 2181 && break; sleep 2; done
nc -z 127.0.0.1 2181 || fail "ZooKeeper did not start; see $BASE/logs/zookeeper.log"

say "Starting Kafka"
if ! nc -z 127.0.0.1 9092 >/dev/null 2>&1; then
  nohup "$KAFKA_HOME/bin/kafka-server-start.sh" "$KAFKA_HOME/config/server.properties" > "$BASE/logs/kafka.log" 2>&1 &
fi
for i in {1..45}; do nc -z 127.0.0.1 9092 && break; sleep 2; done
nc -z 127.0.0.1 9092 || fail "Kafka did not start; see $BASE/logs/kafka.log"

say "Starting Hadoop HDFS (single-node)"
if ! hdfs getconf -confKey fs.defaultFS >/dev/null 2>&1; then fail "Hadoop configuration check failed"; fi
if ! nc -z 127.0.0.1 9000 >/dev/null 2>&1; then
  "$HADOOP_HOME/sbin/start-dfs.sh" || fail "HDFS startup failed; inspect Hadoop logs under $HADOOP_HOME/logs"
fi
for i in {1..30}; do nc -z 127.0.0.1 9000 && break; sleep 2; done
nc -z 127.0.0.1 9000 || say "WARNING: HDFS RPC port 9000 is not responding yet; inspect Hadoop logs."

say "Starting Spark standalone master and worker"
if ! nc -z 127.0.0.1 7077 >/dev/null 2>&1; then
  nohup "$SPARK_HOME/sbin/start-master.sh" > "$BASE/logs/spark-master.log" 2>&1 || true
fi
for i in {1..20}; do nc -z 127.0.0.1 7077 && break; sleep 2; done
if nc -z 127.0.0.1 7077 >/dev/null 2>&1 && ! pgrep -f "org.apache.spark.deploy.worker.Worker" >/dev/null 2>&1; then
  nohup "$SPARK_HOME/sbin/start-worker.sh" spark://127.0.0.1:7077 > "$BASE/logs/spark-worker.log" 2>&1 || true
fi

say "Creating Spark local directories and checking binaries"
mkdir -p "$BASE/data/spark-tmp"
"$HADOOP_HOME/bin/hadoop" version | head -n 2
"$SPARK_HOME/bin/spark-submit" --version 2>&1 | head -n 8
"$KAFKA_HOME/bin/kafka-topics.sh" --version 2>&1 | head -n 2 || true
"$ZOOKEEPER_HOME/bin/zkServer.sh" version 2>&1 | head -n 2 || true

say "Final service checks"
printf 'ZooKeeper 2181: '; nc -z 127.0.0.1 2181 && echo OK || echo FAIL
printf 'Kafka 9092    : '; nc -z 127.0.0.1 9092 && echo OK || echo FAIL
printf 'HDFS 9000     : '; nc -z 127.0.0.1 9000 && echo OK || echo 'NOT READY (check logs)'
printf 'Spark Master : '; nc -z 127.0.0.1 7077 && echo OK || echo 'NOT READY (check logs)'
echo
echo "Installation log: $LOG"
echo "Stack directory : $BASE"
echo "Open a new terminal or run: source ~/.bashrc"
echo "Useful checks: jps ; hdfs dfsadmin -report ; kafka-topics.sh --bootstrap-server 127.0.0.1:9092 --list"
echo "Logs: $BASE/logs/"
say "Big Data stack setup finished. Review any WARNING above."
