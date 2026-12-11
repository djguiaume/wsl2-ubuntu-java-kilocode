package example.legacy;

import java.util.Arrays;
import java.util.List;
import java.util.stream.Collectors;

/** Java 8 sample: lambdas and streams, compiled by the Temurin 8 toolchain. */
public final class App {
    private App() {
    }

    public static void main(String[] args) {
        List<String> jdks = Arrays.asList("8", "17", "21");
        String joined = jdks.stream().map(v -> "temurin-" + v).collect(Collectors.joining(","));
        System.out.println("java8-app OK java.version=" + System.getProperty("java.version") + " jdks=" + joined);
    }
}
