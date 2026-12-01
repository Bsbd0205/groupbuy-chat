package com.groupbuychat.global.rsData;

import com.fasterxml.jackson.annotation.JsonIgnore;

/** 공통 응답 형식. resultCode 앞자리(예: "404-1")가 HTTP 상태 코드입니다. */
public record RsData<T>(String resultCode, @JsonIgnore int statusCode, String msg, T data) {
    public RsData(String resultCode, String msg, T data) {
        this(resultCode, Integer.parseInt(resultCode.split("-", 2)[0]), msg, data);
    }
}
