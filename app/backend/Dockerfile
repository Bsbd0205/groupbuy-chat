# 빌드 컨텍스트: app/  (프론트엔드를 jar 에 함께 넣기 위해)
#   docker build -f app/backend/Dockerfile app

# 1단계: 빌드
FROM gradle:8.14-jdk21 AS builder
WORKDIR /app/backend
COPY backend/build.gradle backend/settings.gradle ./
RUN gradle dependencies --no-daemon -q > /dev/null 2>&1 || true
COPY backend/src src
COPY frontend /app/frontend
RUN gradle bootJar --no-daemon -q

# 2단계: 실행 (JRE 만 포함, root 가 아닌 사용자로 실행)
FROM eclipse-temurin:21-jre
WORKDIR /app
# UID·GID 999 고정: 운영 서버의 업로드 폴더를 deploy.sh 가 999:999 로 만든다. 이름(app)으로만 두면 베이스 이미지가
# 바뀔 때 번호가 달라져 업로드가 실패할 수 있음 (hadolint DL3066)
RUN groupadd --system --gid 999 app && useradd --system --uid 999 --gid app app \
    && mkdir -p /app/uploads && chown -R app:app /app
COPY --from=builder /app/backend/build/libs/*.jar app.jar
USER 999:999
EXPOSE 8080 8081
# 컨테이너 자체 상태 확인 (Trivy DS-0026 조치). 서비스 포트의 /livez 를 써서 관리 포트를 분리해도(운영 8081) 그대로 동작.
# exec 형식(hadolint DL3025)으로 쓰지 않는 이유: curl 실패 코드(7, 22 등)를 Docker 규약의 1 로 바꾸려면 셸의 || 가 필요
HEALTHCHECK --interval=15s --timeout=3s --start-period=90s --retries=3 \
  CMD curl -fsS http://localhost:8080/livez || exit 1
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "app.jar"]
