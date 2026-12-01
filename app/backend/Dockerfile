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
RUN groupadd --system app && useradd --system --gid app app \
    && mkdir -p /app/uploads && chown -R app:app /app
COPY --from=builder /app/backend/build/libs/*.jar app.jar
USER app
EXPOSE 8080
# 컨테이너 자체 상태 확인 (Trivy DS-0026 조치). 로드밸런서·모니터링은 /actuator/health/readiness 사용
HEALTHCHECK --interval=15s --timeout=3s --start-period=90s --retries=3 \
  CMD curl -fsS http://localhost:8080/actuator/health/liveness || exit 1
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "app.jar"]
